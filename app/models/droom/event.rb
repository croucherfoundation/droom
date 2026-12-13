module Droom
  class Event < Droom::DroomRecord
    include Droom::Concerns::Slugged
    include ActionView::Helpers::SanitizeHelper
    include Droom::Concerns::PdfThumbnailable
    include Droom::Concerns::Key
    include Droom::RichText::OptIn
    include Droom::CalendarDescription
    include Droom::CalendarExport
    self.locking_column = :calendar_sequence

    belongs_to :created_by, :class_name => "Droom::User"
    belongs_to :calendar
    belongs_to :event_type

    has_many :invitations, :dependent => :destroy
    has_many :users, :through => :invitations

    has_many :group_invitations, :dependent => :destroy
    has_many :groups, :through => :group_invitations

    has_many :agenda_categories, :dependent => :destroy
    has_many :categories, :through => :agenda_categories
    has_many :documents
    belongs_to :venue, optional: true
    accepts_nested_attributes_for :venue

    belongs_to :event_set, optional: true
    accepts_nested_attributes_for :event_set

    has_many :scraps

    has_folder :within => :event_type #... and subfolders via agenda_categories
    after_destroy :destroy_related_folder
    around_update :update_folder_name

    has_one_attached :compiled_file

    after_save :set_parent_folder_id
    after_save :generate_compiled_pdf_cover

    rich_text_attributes :description, :cover_text
    before_validation :sanitize_rich_text_attributes!, if: -> { description.present? || cover_text.present? }

    validates :start, :presence => true, :date => true
    validates :finish, :date => {:after => :start, :allow_nil => true}
    validates :uuid, :presence => true, :uniqueness => true
    validates :name, :presence => true
    validates :event_type_id, :presence => true

    before_validation :set_uuid
    before_validation :resolve_existing_slug_collision
    before_validation :slug_from_name_and_year
    before_validation :set_default_event_type

    ## Event retrieval in various ways
    #
    # Events differ from other models in that they are visible to all unless marked 'private'.
    # The documents attached to them are only visible to all if marked 'public'.
    #
    scope :all_private, -> { where("private = 1") }
    scope :not_private, -> { where("private <> 1 OR private IS NULL") }
    scope :all_public, -> { where("public = 1 AND private <> 1 OR private IS NULL") }
    scope :not_public, -> { where("public <> 1 OR private = 1)") }

    scope :after, -> datetime { where(['start > ?', datetime]) }

    scope :before, -> datetime { where(['start < :date AND (finish IS NULL or finish < :date)', :date => datetime]) }

    scope :between, -> start, finish { where(['start > :start AND start < :finish AND (finish IS NULL or finish < :finish)', :start => start, :finish => finish]) }

    # Homepage extract only. Screening deadlines remain available in Calendar and feeds.
    scope :for_dashboard_extract, -> {
      screening_types = Droom::EventType.where(slug: "screening").reorder(nil).select(:id)
      where(event_type_id: nil).or(where.not(event_type_id: screening_types))
    }

    scope :future_and_current, -> { where(['(end_date IS NOT NULL AND end_date >= :today) OR (finish > :midnight) OR (finish IS NULL AND start > :midnight)', :midnight => Time.zone.now.beginning_of_day, :today => Time.zone.now.to_date]) }

    scope :finished, -> { where(['(end_date IS NULL OR end_date < :today) AND ((finish < :midnight) OR (finish IS NULL AND start < :midnight))', :midnight => Time.zone.now.beginning_of_day, :today => Time.zone.now.to_date]) }

    scope :unbegun, -> { where(['start > :now', :now => Time.zone.now])}

    scope :by_finish, -> { order("finish ASC") }

    scope :by_date, -> { order("start ASC") }

    scope :by_date_descending, -> { order("start DESC, finish DESC") }

    scope :coincident_with, -> start, finish { where(['(start < :finish AND finish >= :start) OR (finish IS NULL AND start >= :start AND start < :finish)', {:start => start, :finish => finish}]) }

    scope :at_venue, -> venue { where(:venue_id => venue.id) }

    scope :of_type, -> event_type { where(:event_type_id => event_type.id) }

    scope :in_calendar, -> calendar { where(:calendar_id => calendar.id) }

    scope :added_since, -> date { where("created_at > ?", date)}

    scope :other_than, -> event { where.not(id: event.id) }

    scope :except_these_uuids, -> uuids {
      placeholders = uuids.map{'?'}.join(',')
      where(["uuid NOT IN (#{placeholders})", *uuids])
    }

    scope :without_invitations_to, -> user {
      select("droom_events.*")
        .joins("LEFT OUTER JOIN droom_invitations ON droom_events.id = droom_invitations.event_id AND droom_invitations.user_id = #{sanitize(user.id)}")
        .group("droom_events.id")
        .having("COUNT(droom_invitations.id) = 0")
    }

    scope :with_documents, -> {
      select("droom_events.*")
        .joins("INNER JOIN droom_document_attachments ON droom_events.id = droom_document_attachments.attachee_id AND droom_document_attachments.attachee_type = 'Droom::Event'")
        .group("droom_events.id")
    }

    scope :matching, -> fragment {
      fragment = "%#{fragment}%"
      where('droom_events.name like :f OR droom_events.description like :f', :f => fragment)
    }

    scope :current_and_onwards, -> { where(['(start > :start) OR (start BETWEEN :start AND :end) OR (end_date BETWEEN :start AND :end)',
      :start => DateTime.now.beginning_of_month, :end => DateTime.now.end_of_month])
      .order(:start)
    }

    # All of these class methods also return scopes.
    #
    def self.in_the_last(period)           # seconds. eg calendar.occurrences.in_the_last(1.week)
      finish = Time.zone.now
      start = finish - period
      between(start, finish)
    end

    def self.in_year(year)                 # just a number. eg calendar.occurrences.in_year(2010)
      start = DateTime.civil(year)
      finish = start + 1.year
      between(start, finish)
    end

    def self.in_month(year, month)          # numbers. eg calendar.occurrences.in_month(2010, 12)
      start = DateTime.civil(year, month)
      finish = start + 1.month
      between(start, finish)
    end

    def self.in_week(year, week)            # numbers, with a commercial week: eg calendar.occurrences.in_week(2010, 35)
      start = DateTime.commercial(year, week)
      finish = start + 1.week
      between(start, finish)
    end

    def self.on_day (year, month, day)      # numbers: eg calendar.occurrences.on_day(2010, 12, 12)
      start = DateTime.civil(year, month, day)
      finish = start + 1.day
      between(start, finish)
    end

    def self.in_span(span)                  # Chronic::Span
      between(span.begin, span.end)
    end

    def self.falling_within(span)           # Chronic::Span
      coincident_with(span.begin, span.end)
    end

    def self.future
      unbegun.order('start ASC')
    end

    def self.past
      finished.order('start DESC')
    end

    def self.for_scholar
      @event_type = Droom::EventType.find_by_slug('other_events')
      self.where(event_type_id: @event_type.id)
    end

    ## Instance methods
    #
    def invite(user)
      self.users << user
    end

    def attach(doc)
      self.documents << doc
    end

    def stream?
      !!(calendar&.name == "Stream")
    end

    # We store the start and end points of the event as a single DateTime value to make comparison simple.
    # The setters for date and time are overridden to pass strings through chronic's natural language parser
    # and to treat numbers as epoch seconds. These should all work as you'd expect:
    #
    #   event.start = "Tuesday at 11pm"
    #   event.start = "12/12/1969 at 10pm"
    #   event.start = "1347354111"
    #   event.start = Time.zone.now + 1.hour
    #
    def start=(value)
      write_attribute :start, parse_date(value)
    end

    def finish=(value)
      write_attribute :finish, parse_date(value)
    end

    # For interface purposes we often want to separate date and time parts. These getters will return the
    # corresponding Date or Time object.
    #
    # The `tod` gem makes time handling a bit more intuitive by concealing the date part of a Time object.
    #

    def start
      tz = timezone || Time.zone
      if start = read_attribute(:start)
        start.in_time_zone(tz)
      end
    end

    def start_time
      Tod::TimeOfDay(start) if start
    end

    def start_date
      start.to_date if start
    end

    def finish
      tz = timezone || Time.zone
      if finish = read_attribute(:finish)
        finish.in_time_zone(tz)
      end
    end

    def finish_time
      Tod::TimeOfDay(finish) if finish
    end

    def finish_date
      finish.to_date if finish
    end

    def month
      start.strftime("%m")
    end

    def month_name
      start.strftime("%b")
    end

    def year
      start.strftime("%Y")
    end

    def duration
      if finish
        finish - start
      else
        0
      end
    end

    def venue_name
      venue.name if venue
    end

    def venue_name=(name)
      self.venue = Droom::Venue.where(name: name).first_or_create
    end

    def find_or_create_agenda_category(category)
      agenda_categories.where(category_id: category.id).first_or_create
    end

    def categories_for_selection
      cats = categories.map{|c| [c.name, c.id] }
      cats.unshift(['', ''])
      cats
    end

    def attended_by?(user)
      user && user.invited_to?(self)
    end

    def confidential?
      private? || event_type && event_type.confidential?
    end

    def visible_to?(user)
      return screening_visible_to?(user) if event_type&.slug == "screening"
      return true if self.public?
      return true if user.privileged?
      return false if self.confidential?# || Droom.events_private_by_default?
      return true
    end

    def detail_visible_to?(user)
      return screening_visible_to?(user) if event_type&.slug == "screening"
      return true if self.public?
      return false unless user
      return true if user.admin?
      return true if user.invited_to?(self)
      return false if self.private?
      return true
    end

    def screening_visible_to?(user)
      Droom::ScreeningCalendarAccess.visible_to?(self, user)
    end

    def has_anyone?
      invitations.any?
    end

    def has_documents?
      all_documents.any?
    end

    def one_day?
      all_day? && within_day?
    end

    def within_day?
      (!finish || start.to.jd == finish.to.jd || finish == start + 1.day)
    end

    def continuing?
      finish && start < Time.zone.now && finish > Time.zone.now
    end

    def finished?
      start < Time.zone.now && (!finish || finish < Time.zone.now)
    end

    def url_with_protocol
      if url? && url !~ /^https?:\/\//
        "http://#{url}"
      else
        url
      end
    end

    def url_without_protocol
      if url?
        url.sub(/^https?:\/\//, '')
      else
        ""
      end
    end

    def to_ics(user: nil)
      cal = Icalendar::Calendar.new
      cal.add_event(icalendar_event(user: user))
      cal.to_ical
    end

    def as_json(options={})
      json = super
      json[:datestring] = I18n.l start, :format => :natural_with_date
      json
    end

    def as_suggestion
      {
        :type => 'event',
        :prompt => name,
        :value => name,
        :id => id
      }
    end

    def as_search_result
      {
        :type => 'event',
        :prompt => name,
        :value => name,
        :id => id
      }
    end

    def folder_name
      "#{name} (#{month_name} #{year})"
    end

    # prepare existing documents to compile pdf
    def process_attached_documents(doc_id: nil)

      unless doc_id
        self.single_documents.where.not(document_id: nil).destroy_all
        self.thumbnails.where.not(document_id: nil).destroy_all

        documents = self.documents if compile_type == 'all'
        documents = self.documents.where(id: selected_document_ids) if compile_type == 'selected'
        documents = documents.order(:position)
      else
        documents = Droom::Document.where(id: doc_id)
      end

      documents.each do |doc|
        next unless doc.file.attached?

        filepath = download_to_tempfile(doc)

        ext = File.extname(filepath).downcase

        pdf_path = case ext
                   when '.docx', '.doc'
                    convert_docx_to_pdf(filepath)
                   when '.jpg', '.jpeg', '.png', '.bmp', '.tiff', '.gif', '.webp', '.avif'
                    convert_image_to_pdf(filepath)
                   when '.pdf'
                    filepath
                   else
                     nil
                   end

        generate_thumbnails(pdf_path, document_id: doc.id) if pdf_path
      end
    end

    def combined_pdf
      documents = self.single_documents.order(:position)
      return false if documents.empty?

      merged_path = Tempfile.new(['merged', '.pdf'])

      if merge_pdfs(documents, merged_path)
        filename = generate_compiled_pdf_filename
        self.compiled_file.attach(io: File.open(merged_path), filename: filename, content_type: 'application/pdf')
        self.save
        cleanup_file(merged_path)
        return self.compiled_file.attached?
      end
      false
    end

    def compiled_filename
      compiled_file.filename.to_s if compiled_file.attached?
    end

    def transform_cover_text
      return unless cover_text

      transformed_text = self.cover_text
                             .gsub('{{date}}', I18n.l(start, :format => :date_with_week_day))
                             .gsub('{{time}}', I18n.l(start, :format => :just_time))
                             .gsub('{{video_conference_link}}', "<a href='#{video_conference_link}', target='_blank'>here</a>")
                             .gsub('{{dataroom_link}}', "<a href='https://data.croucher.org.hk', target='_blank'>here</a>")
    end

    def generate_compiled_pdf_filename
      shor_codes = {
        2 =>  'IC',
        3 =>  'AC',
        6 =>  'NRC',
        9 =>  'NCF',
        10 =>  'CF',
        11 =>  'AAWG',
        12 =>  'NC'
      }

      [shor_codes[event_type_id], meeting_number, 'Agendabook', '.pdf'].compact.join('')
    end

    def delete_compiled_file
      self.compiled_file.purge
      self.thumbnails.destroy_all
      self.single_documents.destroy_all
    end

  protected

    # Set event_type.folder.id to event.folder.parent_id if event.event_type changed
    #
    def set_parent_folder_id
      if event_type && event_type.folder
        folder.update(parent_id: event_type.folder.id)
      end
    end

    # This is mostly for ical/webcal distributions but we also use it in the API.
    #
    def set_uuid
      self.uuid = UUIDTools::UUID.timestamp_create.to_s if uuid.blank?
    end

    def set_default_event_type
      self.event_type ||= Droom::EventType.default
    end

    def parse_date(value)
      case value
      when Numeric
        Time.at(value)
      when String
        Time.zone.parse(value)
      else
        value
      end
    end

  private

    def destroy_related_folder
      if event_folder = self.folder
        event_folder.destroy
      end
    end

    def update_folder_name
      is_changed = self.name_changed?
      yield
      if is_changed
        if event_folder = self.folder
          event_folder.name = self.folder_name
          event_folder.save
        end
      end
    end

    def compress_pdf_with_ghostscript(input_path, output_path)
      command = "gs -sDEVICE=pdfwrite -dCompatibilityLevel=1.4 -dPDFSETTINGS=/ebook -dNOPAUSE -dQUIET -dBATCH -sOutputFile=#{output_path} #{input_path}"
      result = `#{command}`
      unless $?.success?
        Rails.logger.error("Ghostscript failed: #{result}")
      end
      File.exist?(output_path)
    end

    # merge event attachments and custom upload documents to a single pdf with page numbers
    def merge_pdfs(source_documents, destination_path)
      return false if source_documents.empty?

      font_path = Rails.root.join('app', 'assets', 'stylesheets', 'ui-library', 'fonts', 'MarrSans-Regular.otf')

      begin
        resulted_pdf = CombinePDF.new

        cover_doc = source_documents.first
        remaining_docs = source_documents[1..]

        if cover_doc.file.attached?
          cover_path = download_to_tempfile(cover_doc)

          cover_pdf = CombinePDF.load(cover_path)
          resulted_pdf << cover_pdf
          cleanup_file(cover_path)
        end

        numbered_pdf = CombinePDF.new
        remaining_docs.each do |doc|
          next unless doc.file.attached?

          file_path = download_to_tempfile(doc)
          numbered_pdf << CombinePDF.load(file_path)
          cleanup_file(file_path)
        end

        # Apply custom font page numbers using dynamic page size
        numbered_with_overlay = CombinePDF.new
        numbered_pdf.pages.each_with_index do |page, index|
          media_box = page[:MediaBox].map(&:to_f)
          width  = media_box[2] - media_box[0]
          height = media_box[3] - media_box[1]

          temp_overlay = Tempfile.new(['overlay', '.pdf'])

          # Generate a single-page overlay
          Prawn::Document.generate(temp_overlay.path, page_size: [width, height], margin: 0) do
            font_families.update("MarrSans" => { normal: font_path })
            font "MarrSans"

            fill_color '101820'

            text = "#{index + 1}"
            text_width = width_of(text)
            x = (width - text_width) / 2
            y = 15
            draw_text text, at: [x, y], size: 16
          end

          overlay = CombinePDF.load(temp_overlay.path)
          page << overlay.pages[0]
          numbered_with_overlay << page

          temp_overlay.close
          temp_overlay.unlink
        end

        resulted_pdf << numbered_with_overlay
        resulted_pdf.save(destination_path)

        File.exist?(destination_path)
      rescue => e
        Rails.logger.error("Error processing PDF #{destination_path}: #{e.message}")
        false
      end
    end

    def generate_compiled_pdf_cover
      return unless cover_needs_update?

      generate_pdf_cover
    end

    def cover_needs_update?
      saved_change_to_event_type_id? ||
      saved_change_to_video_conference_link? ||
      saved_change_to_start? ||
      saved_change_to_cover_text? ||
      saved_change_to_short_code? ||
      saved_change_to_color_code?
    end
  end
end
