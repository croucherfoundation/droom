require_relative "csw_staff_authentication_test"
require_relative "../../../droom_client/lib/droom_client/csw_attendee_identity"
$LOAD_PATH.unshift File.expand_path("../../../dashboard_client/lib", __dir__)
require "dashboard_client/attendee_link"

Droom::CswAttendeeIdentitiesController.append_view_path File.expand_path("../../app/views", __dir__)
I18n.load_path += Dir[File.expand_path("../../config/locales/csw_identity.*.yml", __dir__)]

module Csw
  class Attendee
    class << self
      attr_accessor :records, :pool
      def connection_pool = pool
      def find_by(id:) = records.find { |record| record.id.to_s == id.to_s }
      def where(values)
        IdentityTestRelation.new(records.select { |record| values.all? { |key, value| record.public_send(key) == value } })
      end
    end
  end
end

class IdentityTestRelation < Array
  def distinct = self.class.new(uniq)
  def limit(size) = self.class.new(first(size))
  def pluck(name) = map { |record| record.public_send(name) }
  def where = self
  def not(id:) = self.class.new(reject { |record| record.id == id })
  def exists? = any?
end

class IdentityTestPool
  def with_connection = yield(self)
  def quote(value) = "'#{value}'"
  def select_value(_sql) = 1
  def execute(_sql); end
end

class IdentityTestUsers
  attr_accessor :records, :created_attributes
  def initialize(records) = @records = records
  def connection_pool = IdentityTestPool.new
  def undeleted = self
  def find_by(uid:) = records.find { |user| user.uid == uid }
  def from_email(email) = IdentityTestRelation.new(records.select { |user| user.email == email })
  def create!(attributes)
    @created_attributes = attributes
    user = IdentityTestUser.new("new-uid", attributes.fetch(:email), true, true)
    records << user
    user
  end
end

IdentityTestUser = Struct.new(:uid, :email, :confirmed, :active) do
  def confirmed? = confirmed
  def active_for_authentication? = active
  def last_request_at = nil
end

IdentityTestAttendee = Struct.new(:id, :email, :user_uid, :confirmed, :deleted_at, :password_digest, :bookings) do
  def first_name = "CSW"
  def last_name = "Teacher"
  def confirmed? = confirmed
  def with_lock = yield
  def update_column(name, value) = public_send("#{name}=", value)
end

class CswAttendeeIdentityIntegrationTest < Minitest::Test
  def setup
    @old_env = ENV.to_h.slice("DROOM_URL", "DROOM_API_URL", "DROOM_AUTH_SECRET", "CSW_DASHBOARD_URL", "DASHBOARD_API_URL")
    ENV["DROOM_URL"] = "https://data.croucher.org.hk"
    ENV["DROOM_API_URL"] = "http://dataroom.internal:3000"
    ENV["DROOM_AUTH_SECRET"] = "test-secret"
    ENV["CSW_DASHBOARD_URL"] = "https://dashboard.croucherscienceweek.hk"
    ENV["DASHBOARD_API_URL"] = "http://dashboard.internal:3000"
    Settings.csw_authentication = OpenStruct.new(
      identity_linking_enabled: true, allowed_croucher_origins: [ENV.fetch("DROOM_URL")]
    )
    @attendee = IdentityTestAttendee.new(1, "teacher@example.org", nil, true, nil, "unchanged-password", [42])
    Csw::Attendee.records = [@attendee]
    Csw::Attendee.pool = IdentityTestPool.new
    @central_user = IdentityTestUser.new("existing-uid", @attendee.email, true, true)
    @users = IdentityTestUsers.new([])
    @service = Droom::CswAttendeeIdentity.new(settings: Settings.csw_authentication, cache: Rails.cache, users: @users)
    Rails.cache.clear
    @browser = ActionDispatch::Integration::Session.new(STAFF_TEST_APPLICATION)
    @browser.host! "data.croucher.org.hk"
    @browser.https!
    Droom::User.record = @central_user
    @old_csrf = Droom::CswAttendeeIdentitiesController.allow_forgery_protection
    Droom::CswAttendeeIdentitiesController.allow_forgery_protection = true
  end

  def teardown
    %w[DROOM_URL DROOM_API_URL DROOM_AUTH_SECRET CSW_DASHBOARD_URL DASHBOARD_API_URL].each { |key| ENV[key] = @old_env[key] }
    Droom::CswAttendeeIdentitiesController.allow_forgery_protection = @old_csrf
  end

  def exchange
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      ["/api/csw/attendee-identity", "/api/csw/attendee-link/complete", "/api/csw/attendee-link/registration"].each do |path|
        stub.post(path) do |environment|
          host = path == "/api/csw/attendee-identity" ? "https://data.croucher.org.hk" : "https://dashboard.croucherscienceweek.hk"
          response = Rack::MockRequest.new(STAFF_TEST_APPLICATION).post("#{host}#{path}",
            input: environment.body, "CONTENT_TYPE" => "application/json")
          [response.status, response.headers, response.body]
        end
      end
    end
    connection = Faraday.new do |http|
      http.request :json
      http.adapter :test, stubs
    end
    Droom::CswAttendeeIdentity.stub(:new, @service) do
      Faraday.stub(:new, ->(*) { connection }) { yield }
    end
  end

  def pending_link
    @users.records = [@central_user]
    error = assert_raises(DroomClient::CswAttendeeIdentity::LinkRequired) do
      DroomClient::CswAttendeeIdentity.resolve(attendee: @attendee)
    end
    error.authorization_url
  end

  def test_new_identity_is_minimal_and_existing_link_is_silent
    exchange do
      uid = DroomClient::CswAttendeeIdentity.resolve(attendee: @attendee)
      assert_equal "new-uid", uid
      refute @users.created_attributes.key?(:password)
      assert_equal %i[confirmed defer_confirmation email family_name given_name user_group], @users.created_attributes.keys.sort
      Csw::AttendeeIdentity.link(attendee: @attendee, email: @attendee.email, uid: uid)
      assert_equal uid, DroomClient::CswAttendeeIdentity.resolve(attendee: @attendee)
      assert_equal 1, @users.records.size
      assert_equal "unchanged-password", @attendee.password_digest
      assert_equal [42], @attendee.bookings
    end
  end

  def test_email_collision_requires_central_sign_in_and_explicit_confirmation
    exchange do
      url = pending_link
      assert_nil @attendee.user_uid
      assert_nil @users.created_attributes
      Droom::User.record = nil
      @browser.get url
      assert_equal 302, @browser.response.status
      assert_includes @browser.response.location, "/users/sign_in?"
      assert_nil @attendee.user_uid

      Droom::User.record = @central_user
      @browser.get url
      assert_equal 200, @browser.response.status
      assert_includes @browser.response.body, "Confirm account link"
      document = Nokogiri::HTML(@browser.response.body)
      token = document.at_css('input[name="authenticity_token"]')&.[]("value")
      code = URI.decode_www_form(URI.parse(url).query).to_h.fetch("code")
      @browser.post "/csw/account-link", params: { code: code, authenticity_token: token }
      assert_equal 200, @browser.response.status
      assert_equal @central_user.uid, @attendee.user_uid
      assert_equal @central_user.uid, DroomClient::CswAttendeeIdentity.resolve(attendee: @attendee)
      @browser.post "/csw/account-link", params: { code: code, authenticity_token: token }
      assert_equal 409, @browser.response.status
      assert_equal "unchanged-password", @attendee.password_digest
    end
  end

  def test_link_confirmation_requires_csrf_even_with_a_croucher_session
    exchange do
      url = pending_link
      @browser.get url
      code = URI.decode_www_form(URI.parse(url).query).to_h.fetch("code")
      assert_raises(ActionController::InvalidAuthenticityToken) do
        @browser.post "/csw/account-link", params: { code: code }
      end
      assert_nil @attendee.user_uid
    end
  end

  def test_other_central_account_cannot_claim_the_link
    exchange do
      url = pending_link
      code = URI.decode_www_form(URI.parse(url).query).to_h.fetch("code")
      assert_raises(Droom::CswAttendeeIdentity::Refused) do
        @service.complete(code: code, user: IdentityTestUser.new("wrong-uid", "other@example.org", true, true))
      end
      assert_nil @attendee.user_uid
      Time.stub(:now, Time.now + 601) do
        assert_raises(Droom::CswAttendeeIdentity::Refused) { @service.pending(code) }
      end
    end
  end

  def test_registration_collision_is_guidance_not_an_attendee_or_password_update
    exchange do
      result = DashboardClient::AttendeeLink.registration(uid: @central_user.uid, email: @attendee.email)
      assert_equal "attendee_sign_in_required", result.fetch("status")
      assert_nil @attendee.user_uid
      assert_equal "unchanged-password", @attendee.password_digest
      result = DashboardClient::AttendeeLink.registration(uid: @central_user.uid, email: "new@example.org")
      assert_equal "attendee_registration_required", result.fetch("status")
      assert_equal 1, Csw::Attendee.records.size
    end
  end

  def test_conflicts_duplicate_emails_and_duplicate_uids_are_not_overwritten
    @attendee.user_uid = "old-uid"
    assert_raises(Csw::AttendeeIdentity::Conflict) do
      Csw::AttendeeIdentity.link(attendee: @attendee, email: @attendee.email, uid: "new-uid")
    end
    @attendee.user_uid = nil
    Csw::Attendee.records << IdentityTestAttendee.new(2, "other@example.org", "existing-uid", true)
    assert_raises(Csw::AttendeeIdentity::Conflict) do
      Csw::AttendeeIdentity.link(attendee: @attendee, email: @attendee.email, uid: "existing-uid")
    end
    assert_nil @attendee.user_uid
    exchange do
      @users.records = [@central_user, IdentityTestUser.new("duplicate", @attendee.email, true, true)]
      assert_raises(DroomClient::CswAttendeeIdentity::Refused) { DroomClient::CswAttendeeIdentity.resolve(attendee: @attendee) }
    end
  end

  def test_expired_wrong_purpose_and_replayed_proofs_are_rejected
    verifier = @service.send(:verifier)
    data = { "attendee_id" => "1", "email" => @attendee.email, "confirmed" => true,
      "audience" => ENV.fetch("DROOM_URL"), "jti" => "a" * 64 }
    assert_raises(Droom::CswAttendeeIdentity::Refused) do
      @service.resolve(verifier.generate(data, expires_in: 60.seconds, purpose: "school_tour_handoff"))
    end
    token = verifier.generate(data, expires_in: 60.seconds, purpose: "csw-attendee-identity")
    Time.stub(:now, Time.now + 61) do
      assert_raises(Droom::CswAttendeeIdentity::Refused) { @service.resolve(token) }
    end
    @service.resolve(token)
    assert_raises(Droom::CswAttendeeIdentity::Refused) { @service.resolve(token) }
  end

  def test_unsigned_and_replayed_dashboard_link_requests_are_rejected
    @browser.post "/api/csw/attendee-link/complete", params: { attendee_id: 1, uid: "forged" }
    assert_equal 401, @browser.response.status
    verifier = ActiveSupport::MessageVerifier.new(
      OpenSSL::HMAC.digest("SHA256", "test-secret", "csw-attendee-link-v1"), digest: "SHA256", serializer: JSON
    )
    token = verifier.generate({
      "action" => "complete", "attendee_id" => "1", "email" => @attendee.email,
      "uid" => @central_user.uid, "audience" => ENV.fetch("CSW_DASHBOARD_URL"), "jti" => "a" * 64
    }, expires_in: 60.seconds, purpose: "csw-attendee-link")
    @browser.post "/api/csw/attendee-link/complete", params: { token: token }
    assert_equal 200, @browser.response.status
    @browser.post "/api/csw/attendee-link/complete", params: { token: token }
    assert_equal 401, @browser.response.status
    assert_equal @central_user.uid, @attendee.user_uid
  end

  def test_service_failures_are_explicit_and_never_return_a_ready_identity
    Faraday.stub(:new, ->(*) { raise Faraday::ConnectionFailed, "offline" }) do
      assert_raises(DroomClient::CswAttendeeIdentity::Unavailable) do
        DroomClient::CswAttendeeIdentity.resolve(attendee: @attendee)
      end
      assert_raises(DashboardClient::AttendeeLink::Unavailable) do
        DashboardClient::AttendeeLink.registration(uid: @central_user.uid, email: @attendee.email)
      end
    end
    assert_nil @attendee.user_uid
    assert_empty @users.records
  end

  def test_unconfirmed_attendees_and_missing_linked_users_never_trigger_provisioning
    exchange do
      @attendee.confirmed = false
      assert_raises(DroomClient::CswAttendeeIdentity::Refused) do
        DroomClient::CswAttendeeIdentity.resolve(attendee: @attendee)
      end
      @attendee.confirmed = true
      @attendee.user_uid = "gone"
      assert_raises(DroomClient::CswAttendeeIdentity::Refused) do
        DroomClient::CswAttendeeIdentity.resolve(attendee: @attendee)
      end
      @attendee.user_uid = " padded-uid "
      assert_raises(DroomClient::CswAttendeeIdentity::Refused) do
        DroomClient::CswAttendeeIdentity.resolve(attendee: @attendee)
      end
      assert_empty @users.records
      assert_nil @users.created_attributes
    end
  end

  def test_invalid_configuration_fails_before_network_requests
    Faraday.stub(:new, ->(*) { flunk "Invalid configuration made an HTTP request" }) do
      Settings.csw_authentication.allowed_croucher_origins = nil
      assert_raises(DroomClient::CswAttendeeIdentity::Unavailable) do
        DroomClient::CswAttendeeIdentity.resolve(attendee: @attendee)
      end
      ENV["CSW_DASHBOARD_URL"] = "https://dashboard.croucherscienceweek.hk/unapproved-path"
      assert_raises(DashboardClient::AttendeeLink::Unavailable) do
        DashboardClient::AttendeeLink.registration(uid: @central_user.uid, email: @attendee.email)
      end
    end
  end

  def test_duplicate_attendee_emails_and_changed_ownership_require_review
    Csw::Attendee.records << IdentityTestAttendee.new(2, @attendee.email, nil, true)
    assert_raises(Csw::AttendeeIdentity::Conflict) do
      Csw::AttendeeIdentity.link(attendee: @attendee, email: @attendee.email, uid: "uid")
    end
    Csw::Attendee.records = [@attendee]
    original_email = @attendee.email
    @attendee.email = "changed@example.org"
    assert_raises(Csw::AttendeeIdentity::Conflict) do
      Csw::AttendeeIdentity.link(attendee: @attendee, email: original_email, uid: "uid")
    end
    assert_nil @attendee.user_uid
  end

  def test_flags_off_disable_every_new_endpoint_without_side_effects
    Settings.csw_authentication.identity_linking_enabled = false
    [
      [:post, "/api/csw/attendee-identity"], [:get, "/csw/account-link"],
      [:post, "/csw/account-link"], [:post, "/api/csw/attendee-link/registration"],
      [:post, "/api/csw/attendee-link/complete"]
    ].each do |method, path|
      @browser.public_send(method, path)
      assert_equal 404, @browser.response.status
    end
    assert_nil @attendee.user_uid
    assert_empty @users.records
  end
end
