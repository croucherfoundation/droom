require "minitest/autorun"
require "minitest/mock"
require "rails"
require "action_controller/railtie"
require "action_dispatch/testing/integration"
require "ostruct"
require "tmpdir"
require "active_record"

module Api
  module Csw; end
end
module Csw
  class PersonalAttendeeContext
    class Conflict < StandardError; end
    class Unavailable < StandardError; end
  end
end

$LOAD_PATH.unshift File.expand_path("../../../droom_client/lib", __dir__)
require_relative "../../../../dashboard/app/controllers/concerns/internal_redirects"
module JsonWebToken
  def jwt_encode(payload, _expires = nil) = "jwt-#{payload.fetch(:attendee_id)}"
end
require_relative "../../../droom_client/lib/droom_client/csw_staff_authentication"
require_relative "../../app/services/droom/csw_staff_authentication"
require_relative "../../lib/droom/auth_cookie"
require "devise"
require_relative "../../app/controllers/droom/csw_staff_authentications_controller"
require_relative "../../../../dashboard/app/controllers/api/csw/staff_authentications_controller"
require_relative "../../app/services/droom/csw_attendee_identity"
require_relative "../../app/controllers/droom/csw_attendee_identities_controller"
require_relative "../../../../dashboard/app/services/csw/attendee_identity"
require_relative "../../../../dashboard/app/controllers/api/csw/attendee_links_controller"

module Settings
  class << self
    attr_accessor :csw_authentication
    def url = "https://data.croucher.org.hk"
    def auth
      OpenStruct.new(secret: "test-secret", cookie_name: "_central_auth", cookie_domain: ".croucher.org.hk", cookie_period: 30)
    end
  end
end

module Droom
  class User
    class << self
      attr_accessor :record
      def undeleted = self
      def find_by(unique_session_id:)
        record if record&.unique_session_id == unique_session_id
      end
    end
  end
end

class CswStaffTestWarden
  def authenticate(*) = Droom::User.record
end

class CswStaffTestMiddleware
  def initialize(app) = @app = app
  def call(environment)
    environment["warden"] = CswStaffTestWarden.new
    @app.call(environment)
  end
end

class CswStaffTestApplication < Rails::Application
  config.root = Dir.tmpdir
  config.eager_load = false
  config.secret_key_base = "staff-authentication-test-secret-" * 4
  config.hosts = []
  config.logger = Logger.new(IO::NULL)
  config.cache_store = :memory_store
  config.active_support.to_time_preserves_timezone = :zone
  config.action_dispatch.cookies_serializer = :json
  config.action_dispatch.show_exceptions = :none
  config.session_store :cookie_store, key: "_csw_identity_test"
  config.middleware.use CswStaffTestMiddleware
end

STAFF_TEST_APPLICATION = CswStaffTestApplication.initialize!
STAFF_TEST_APPLICATION.routes.draw do
  get "/api/csw/staff-authentication/start", to: "api/csw/staff_authentications#start"
  get "/api/csw/staff-authentication/callback", to: "api/csw/staff_authentications#callback"
  get "/api/csw/staff-authentication", to: "api/csw/staff_authentications#show"
  delete "/api/csw/staff-authentication", to: "api/csw/staff_authentications#destroy"
  post "/api/csw/staff-authentication/personal", to: "api/csw/staff_authentications#personal"
  get "/csw/staff-authentication/authorize", to: Droom::CswStaffAuthenticationsController.action(:authorize)
  post "/api/csw/staff-authentication/redeem", to: Droom::CswStaffAuthenticationsController.action(:redeem)
  post "/api/csw/staff-authentication/verify", to: Droom::CswStaffAuthenticationsController.action(:verify)
  post "/api/csw/staff-authentication/sign_out", to: Droom::CswStaffAuthenticationsController.action(:sign_out)
  post "/api/csw/staff-authentication/personal_attendee",
       to: Droom::CswStaffAuthenticationsController.action(:personal_attendee)
  post "/api/csw/attendee-identity", to: Droom::CswAttendeeIdentitiesController.action(:resolve)
  get "/csw/account-link", to: Droom::CswAttendeeIdentitiesController.action(:show)
  post "/csw/account-link", to: Droom::CswAttendeeIdentitiesController.action(:complete)
  post "/api/csw/attendee-link/complete", to: "api/csw/attendee_links#complete"
  post "/api/csw/attendee-link/registration", to: "api/csw/attendee_links#registration"
end

class CswStaffAuthenticationIntegrationTest < Minitest::Test
  Staff = Struct.new(:unique_session_id, :active, :staff) do
    def uid = "staff-uid"
    def email = "staff@example.test"
    def given_name = "Croucher"
    def family_name = "Staff"
    def active_for_authentication? = active
    def staff? = staff
    def admin? = false
    def permitted?(_permission) = false
    def last_request_at = nil
    def colloquial_name = "Croucher Staff"
    def image = OpenStruct.new(attached?: false)
    def reset_session_ids!
      self.unique_session_id = "rotated-session"
      true
    end
  end

  def setup
    @environment = ENV.slice("DROOM_URL", "DROOM_API_URL", "DROOM_AUTH_SECRET", "CSW_DASHBOARD_URL")
    ENV["DROOM_URL"] = "https://data.croucher.org.hk"
    ENV["DROOM_API_URL"] = "https://data.croucher.org.hk"
    ENV["DROOM_AUTH_SECRET"] = "test-secret"
    ENV["CSW_DASHBOARD_URL"] = "https://dashboard.croucherscienceweek.hk"
    Settings.csw_authentication = OpenStruct.new(
      staff_login_enabled: true, identity_linking_enabled: true,
      personal_attendee_enabled: false, handoff_ttl_seconds: 60,
      allowed_croucher_origins: ["https://data.croucher.org.hk"],
      allowed_csw_callback_urls: ["https://dashboard.croucherscienceweek.hk/api/csw/staff-authentication/callback"]
    )
    Droom::User.record = Staff.new("central-session", true, true)
    Rails.cache.clear
    @browser = new_browser
  end

  def teardown
    %w[DROOM_URL DROOM_API_URL DROOM_AUTH_SECRET CSW_DASHBOARD_URL].each { |key| ENV[key] = @environment[key] }
  end

  def new_browser
    ActionDispatch::Integration::Session.new(STAFF_TEST_APPLICATION).tap do |browser|
      browser.host! "dashboard.croucherscienceweek.hk"
      browser.https!
    end
  end

  def with_real_exchange
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      %w[redeem verify sign_out personal_attendee].each do |action|
        stub.post("/api/csw/staff-authentication/#{action}") do |environment|
          result = Rack::MockRequest.new(STAFF_TEST_APPLICATION).post(
            "https://data.croucher.org.hk#{environment.url.path}",
            input: environment.body,
            "CONTENT_TYPE" => "application/json",
            "HTTP_AUTHORIZATION" => environment.request_headers["Authorization"]
          )
          [result.status, result.headers, result.body]
        end
      end
    end
    connection = Faraday.new do |http|
      http.request :json
      http.adapter :test, stubs
    end
    Faraday.stub(:new, ->(*) { connection }) { yield }
  end

  def authorize
    @browser.get "/api/csw/staff-authentication/start", params: { return_to: "/events" }
    assert_equal 302, @browser.response.status
    assert_equal "data.croucher.org.hk", URI.parse(@browser.response.location).host
    @browser.follow_redirect!
    assert_equal 302, @browser.response.status
    assert_equal "dashboard.croucherscienceweek.hk", URI.parse(@browser.response.location).host
    @browser.response.location
  end

  def test_full_cross_domain_handoff_creates_only_an_encrypted_staff_cookie
    with_real_exchange do
      callback = authorize
      refute_includes callback, "central-session"
      @browser.follow_redirect!
      assert_equal 302, @browser.response.status
      assert_equal "https://dashboard.croucherscienceweek.hk/events", @browser.response.location
      cookie = @browser.response.headers["Set-Cookie"].to_s
      assert_includes cookie, "csw_staff_session="
      assert_includes cookie.downcase, "secure"
      assert_includes cookie.downcase, "httponly"
      refute_includes cookie, "central-session"
      refute_match(/domain=/i, cookie)

      @browser.get "/api/csw/staff-authentication"
      assert_equal 200, @browser.response.status
      data = JSON.parse(@browser.response.body)
      assert_equal "croucher_staff", data["session_type"]
      assert_equal %w[account_url display_name profile_image_url], data["profile"].keys.sort
      refute_includes @browser.response.body, "central-session"
      assert_equal "private, no-store", @browser.response.headers["Cache-Control"]
      assert_equal "no-referrer", @browser.response.headers["Referrer-Policy"]
    end
  end

  def test_callback_requires_the_original_browser_and_matching_state
    callback = authorize
    attacker = new_browser
    attacker.get callback
    assert_equal 401, attacker.response.status
    refute attacker.response.headers["Set-Cookie"].to_s.include?("csw_staff_session=")

    uri = URI.parse(callback)
    query = URI.decode_www_form(uri.query).to_h.merge("state" => "c" * 64)
    @browser.host! "dashboard.croucherscienceweek.hk"
    @browser.get uri.path, params: query
    assert_equal 401, @browser.response.status
  end

  def test_expired_transaction_and_callback_replay_are_rejected
    callback = authorize
    Time.stub(:now, Time.now + 61) do
      @browser.get callback
      assert_equal 401, @browser.response.status
    end
    with_real_exchange do
      callback = authorize
      @browser.follow_redirect!
      assert_equal 302, @browser.response.status
      @browser.get callback
      assert_equal 401, @browser.response.status
    end
  end

  def test_central_revocation_clears_local_staff_session
    with_real_exchange do
      authorize
      @browser.follow_redirect!
      Droom::User.record.unique_session_id = "rotated"
      @browser.get "/api/csw/staff-authentication"
      assert_equal 200, @browser.response.status
      data = JSON.parse(@browser.response.body)
      assert_equal "guest", data["session_type"]
      assert_nil data["profile"]
      assert_equal false, data["recognition_required"]
      assert data["csrf_token"].present?
      assert_includes @browser.response.headers["Set-Cookie"].to_s, "csw_staff_session="
    end
  end

  def test_network_error_is_not_reported_as_guest_or_success
    with_real_exchange do
      authorize
      @browser.follow_redirect!
    end
    Faraday.stub(:new, ->(*) { raise Faraday::ConnectionFailed, "unavailable" }) do
      @browser.get "/api/csw/staff-authentication"
      assert_equal 503, @browser.response.status
      assert_equal "staff_authentication_unavailable", JSON.parse(@browser.response.body)["code"]
      refute_includes @browser.response.body, "central-session"
    end
  end

  def test_disabled_endpoints_do_not_authenticate_or_create_sessions
    Settings.csw_authentication.staff_login_enabled = false
    %w[/api/csw/staff-authentication/start /api/csw/staff-authentication/callback /api/csw/staff-authentication /csw/staff-authentication/authorize].each do |path|
      @browser.get path
      assert_equal 404, @browser.response.status
      refute @browser.response.headers["Set-Cookie"].to_s.include?("csw_staff_session=")
    end
  end

  def test_non_staff_and_absent_croucher_sessions_do_not_get_staff_cookies
    Droom::User.record.staff = false
    authorize
    @browser.follow_redirect!
    assert_equal 401, @browser.response.status
    assert_equal "invalid_staff_handoff", JSON.parse(@browser.response.body)["code"]
    refute @browser.response.headers["Set-Cookie"].to_s.include?("csw_staff_session=")

    Droom::User.record = nil
    @browser = new_browser
    authorize
    @browser.follow_redirect!
    assert_equal 302, @browser.response.status
    refute @browser.response.headers["Set-Cookie"].to_s.include?("csw_staff_session=")
  end

  def test_server_redemption_rejects_missing_credentials_without_consuming_code
    with_real_exchange do
      callback = authorize
      query = URI.decode_www_form(URI.parse(callback).query).to_h
      unauthorized = Rack::MockRequest.new(STAFF_TEST_APPLICATION).post(
        "https://data.croucher.org.hk/api/csw/staff-authentication/redeem",
        "CONTENT_TYPE" => "application/json", input: { code: query["code"] }.to_json
      )
      assert_equal 401, unauthorized.status
      @browser.follow_redirect!
      assert_equal 302, @browser.response.status
    end
  end
end
