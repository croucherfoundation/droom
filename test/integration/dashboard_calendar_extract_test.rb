# Run via the data room Rails test runner with a user fixture.
require "minitest/autorun"

class DashboardCalendarExtractTest < Minitest::Test
  def run
    raise "Test database required" unless Rails.env.test?

    result = nil
    Droom::Event.transaction(requires_new: true) do
      result = super
      raise ActiveRecord::Rollback
    end
    result
  end

  def setup
    @calendar = Droom::Calendar.default_calendar
    @user = Droom::User.first!
    @ability = Class.new { include CanCan::Ability }.new
    @ability.can :read, Droom::Event, private: false, uuid: "dashboard-test"
    @types = %w[screening award_interviews other_events].map do |slug|
      Droom::EventType.find_by(slug: slug) || begin
        Droom::EventType.insert_all!([{ name: slug, slug: slug }])
        Droom::EventType.find_by!(slug: slug)
      end
    end
    controller = Droom::DashboardController.new
    controller.set_request! ActionDispatch::TestRequest.create
    controller.set_response! ActionDispatch::TestResponse.new
    @view = controller.view_context
    user, ability = @user, @ability
    @view.define_singleton_method(:current_user) { user }
    @view.define_singleton_method(:current_ability) { ability }
    @view.define_singleton_method(:scholar?) { false }
  end

  def test_screening_stays_in_calendar_but_out_of_both_extracts_and_the_past_fallback
    screening, interview, meeting = @types
    [-1, 1].each do |sign|
      add_event("Panel", screening, sign)
      add_event("Restricted", meeting, 2 * sign, hidden: true)
    end
    assert_empty links("events")
    assert_empty links("past_events")
    [-1, 1].each do |sign|
      [interview, nil, meeting, meeting, meeting, meeting].each_with_index do |type, i|
        add_event("Meeting #{sign}/#{i}", type, (3 + i) * sign)
      end
      assert_equal (0..4).map { |i| "Meeting #{sign}/#{i}" }, links("events")
      assert_equal (0..4).map { |i| "Meeting -1/#{i}" }, links("past_events")
    end
    assert_equal 2, @calendar.events.accessible_by(@ability).where(event_type: screening).count
    @view.define_singleton_method(:scholar?) { true }
    assert_equal (2..5).map { |i| "Meeting -1/#{i}" }, links("past_events")
  end

  private

  def add_event(name, type, days, hidden: false)
    Droom::Event.insert_all!([{
      name: name, slug: name.parameterize, timezone: "Hong Kong", uuid: "dashboard-test",
      calendar_id: @calendar.id, event_type_id: type&.id, start: days.days.from_now,
      private: hidden, created_at: Time.current, updated_at: Time.current
    }])
  end

  def links(partial)
    html = @view.render(partial: "droom/dashboard/#{partial}")
    Nokogiri::HTML.fragment(html).css("a.name[href]").map(&:text)
  end
end
