require "minitest/autorun"
require "minitest/mock"
require "active_support/all"
require "ostruct"
require_relative "../../app/services/droom/csw_staff_authentication"

class CswStaffAuthenticationTest < Minitest::Test
  CALLBACK = "https://dashboard.croucherscienceweek.hk/api/csw/staff-authentication/callback"

  class User
    attr_accessor :unique_session_id, :active, :admin, :staff, :timed_out, :permissions

    def initialize
      @unique_session_id = "central-session"
      @active, @admin, @staff, @timed_out = true, false, true, false
      @permissions = []
    end

    def active_for_authentication? = active
    def admin? = admin
    def staff? = staff
    def permitted?(permission) = permissions.include?(permission)
    def last_request_at = Time.current
    def timedout?(_time) = timed_out
    def uid = "staff-uid"
    def colloquial_name = "Croucher Staff"
    def email = "staff@example.test"
    def given_name = "Croucher"
    def family_name = "Staff"
    def image = OpenStruct.new(attached?: false)
    def reset_session_ids!
      self.unique_session_id = "rotated-session"
      true
    end
  end

  class Users
    attr_accessor :user
    def initialize(user) = @user = user
    def undeleted = self
    def find_by(unique_session_id:)
      user if user&.unique_session_id == unique_session_id
    end
  end

  def setup
    @settings = OpenStruct.new(
      staff_login_enabled: true, personal_attendee_enabled: false, handoff_ttl_seconds: 60,
      allowed_croucher_origins: ["https://data.croucher.org.hk"],
      allowed_csw_callback_urls: [CALLBACK]
    )
    @cache = ActiveSupport::Cache::MemoryStore.new
    @user = User.new
    @users = Users.new(@user)
    @authentication = Droom::CswStaffAuthentication.new(settings: @settings, cache: @cache, users: @users)
    @verifier = "a" * 64
    @challenge = Base64.urlsafe_encode64(Digest::SHA256.digest(@verifier), padding: false)
    @old_origin = ENV["DROOM_URL"]
    @old_secret = ENV["DROOM_AUTH_SECRET"]
    @old_dashboard_url = ENV["CSW_DASHBOARD_URL"]
    ENV["DROOM_URL"] = "https://data.croucher.org.hk"
    ENV["DROOM_AUTH_SECRET"] = "test-secret"
    ENV["CSW_DASHBOARD_URL"] = "https://dashboard.croucherscienceweek.hk"
  end

  def teardown
    ENV["DROOM_URL"] = @old_origin
    ENV["DROOM_AUTH_SECRET"] = @old_secret
    ENV["CSW_DASHBOARD_URL"] = @old_dashboard_url
  end

  def issue(callback: CALLBACK)
    @authentication.issue(user: @user, callback_url: callback, state: "b" * 64, challenge: @challenge)
  end

  def redeem(code, **overrides)
    @authentication.redeem(**{ code: code, callback_url: CALLBACK, verifier: @verifier }.merge(overrides))
  end

  def test_opaque_code_returns_minimum_identity_only_after_redemption
    code = issue
    refute_includes code, @user.unique_session_id
    identity = redeem(code)
    assert_equal "central-session", identity["session_token"]
    assert_equal({
      "display_name" => "Croucher Staff",
      "account_url" => "https://data.croucher.org.hk/users/staff-uid/edit",
      "profile_image_url" => nil
    }, identity["profile"])
    assert_raises(Droom::CswStaffAuthentication::Invalid) { redeem(code) }
  end

  def test_identity_includes_the_existing_uploaded_profile_image
    image = OpenStruct.new(attached?: true, url: "https://croucher-private.s3.ap-southeast-1.amazonaws.com/staff.jpg")
    @user.stub(:image, image) do
      assert_equal image.url, @authentication.identity("central-session").dig("profile", "profile_image_url")
    end

  end

  def test_sign_out_revokes_the_central_session_and_is_idempotent
    assert_equal({ "signed_out" => true }, @authentication.sign_out("central-session"))
    assert_equal "rotated-session", @user.unique_session_id
    assert_raises(Droom::CswStaffAuthentication::Invalid) { @authentication.identity("central-session") }
    assert_equal({ "signed_out" => true }, @authentication.sign_out("central-session"))
  end

  def test_personal_attendee_identity_is_feature_gated_and_minimal
    assert_raises(Droom::CswStaffAuthentication::Disabled) do
      @authentication.personal_attendee("central-session")
    end
    @settings.personal_attendee_enabled = true
    identity = @authentication.personal_attendee("central-session")
    assert_equal({
      "uid" => "staff-uid",
      "email" => "staff@example.test",
      "given_name" => "Croucher",
      "family_name" => "Staff"
    }, identity)
    refute identity.key?("session_token")
  end

  def test_sign_out_never_reports_success_when_session_reset_fails
    @user.stub(:reset_session_ids!, false) do
      assert_raises(Droom::CswStaffAuthentication::Unavailable) { @authentication.sign_out("central-session") }
    end
    assert_equal "central-session", @user.unique_session_id
  end

  def test_sign_out_does_not_revoke_non_staff_and_disabled_sessions
    @user.staff = false
    assert_raises(Droom::CswStaffAuthentication::Invalid) { @authentication.sign_out("central-session") }
    assert_equal "central-session", @user.unique_session_id
    @settings.staff_login_enabled = false
    assert_raises(Droom::CswStaffAuthentication::Disabled) { @authentication.sign_out("central-session") }
  end

  def test_replay_claim_is_atomic_for_concurrent_redeemers
    code = issue
    results = 4.times.map do
      Thread.new do
        redeem(code)
        :success
      rescue Droom::CswStaffAuthentication::Invalid
        :rejected
      end
    end.map(&:value)
    assert_equal 1, results.count(:success)
    assert_equal 3, results.count(:rejected)
  end

  def test_expired_code_is_rejected
    code = issue
    Time.stub(:now, Time.now + 61) do
      assert_raises(Droom::CswStaffAuthentication::Invalid) { redeem(code) }
    end
  end

  def test_callback_and_browser_verifier_must_match_before_consumption
    code = issue
    assert_raises(Droom::CswStaffAuthentication::Invalid) { redeem(code, verifier: "c" * 64) }
    assert_raises(Droom::CswStaffAuthentication::Invalid) { redeem(code, callback_url: "https://evil.example/callback") }
    assert_equal "central-session", redeem(code)["session_token"]
  end

  def test_revoked_timed_out_and_inactive_sessions_are_rejected
    code = issue
    @user.unique_session_id = "rotated"
    assert_raises(Droom::CswStaffAuthentication::Invalid) { redeem(code) }
    assert_raises(Droom::CswStaffAuthentication::Invalid) { @authentication.identity("central-session") }

    @user.unique_session_id = "central-session"
    @user.timed_out = true
    assert_raises(Droom::CswStaffAuthentication::Invalid) { @authentication.identity("central-session") }
    @user.timed_out = false
    @user.active = false
    assert_raises(Droom::CswStaffAuthentication::Invalid) { @authentication.identity("central-session") }
  end

  def test_removing_staff_permission_invalidates_the_derived_identity
    code = issue
    @user.staff = false
    assert_raises(Droom::CswStaffAuthentication::Invalid) { redeem(code) }
    @user.permissions = ["csw.login"]
    assert_equal "central-session", @authentication.identity("central-session")["session_token"]
  end

  def test_disabled_configuration_never_queries_users
    @settings.staff_login_enabled = false
    @users.stub(:undeleted, -> { flunk "Disabled flow queried users" }) do
      assert_raises(Droom::CswStaffAuthentication::Disabled) { issue }
      assert_raises(Droom::CswStaffAuthentication::Disabled) { @authentication.identity("central-session") }
    end
  end

  def test_unapproved_callbacks_invalid_state_and_unsafe_configuration_are_rejected
    assert_raises(Droom::CswStaffAuthentication::Invalid) { issue(callback: "https://evil.example/callback") }
    assert_raises(Droom::CswStaffAuthentication::Invalid) do
      @authentication.validate_request!(callback_url: CALLBACK, state: "invalid", challenge: @challenge)
    end
    [0, 61, "60"].each do |ttl|
      @settings.handoff_ttl_seconds = ttl
      assert_raises(Droom::CswStaffAuthentication::ConfigurationError) { issue }
    end
    @settings.handoff_ttl_seconds = 60
    @settings.allowed_csw_callback_urls = ["https://user@croucherscienceweek.hk/callback"]
    assert_raises(Droom::CswStaffAuthentication::ConfigurationError) { issue }
  end

  def test_cache_failure_does_not_issue_a_successful_code
    @cache.stub(:write, false) do
      assert_raises(Droom::CswStaffAuthentication::Unavailable) { issue }
    end
  end

  def test_callback_requires_the_configured_dashboard_endpoint
    ENV["CSW_DASHBOARD_URL"] = "https://attacker.example"
    assert_raises(Droom::CswStaffAuthentication::ConfigurationError) { issue }
  end

  def test_server_credential_is_required_for_the_client
    assert_raises(Droom::CswStaffAuthentication::Invalid) { @authentication.authenticate_client!("wrong-client") }
    credential = OpenSSL::HMAC.hexdigest("SHA256", "test-secret", "csw-staff-authentication-v1")
    @authentication.authenticate_client!(credential)
  end
end
