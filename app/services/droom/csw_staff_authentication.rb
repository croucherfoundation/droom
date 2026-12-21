require "base64"
require "digest"
require "erb"
require "openssl"
require "securerandom"
require "uri"
require "active_support/security_utils"

module Droom
  class CswStaffAuthentication
    class Disabled < StandardError; end
    class Invalid < StandardError; end
    class ConfigurationError < StandardError; end
    class Unavailable < StandardError; end

    def initialize(settings: Settings.csw_authentication, cache: Rails.cache, users: Droom::User)
      @settings, @cache, @users = settings, cache, users
    end

    def validate_request!(callback_url:, state:, challenge:)
      validate_configuration!
      raise Invalid, "Callback is not allowed" unless callback_url == configured_callback_url &&
        @settings.allowed_csw_callback_urls.include?(callback_url)
      raise Invalid, "Invalid browser state" unless state.is_a?(String) && state.match?(/\A[0-9a-f]{64}\z/)
      raise Invalid, "Invalid code challenge" unless challenge.is_a?(String) && challenge.match?(/\A[A-Za-z0-9_-]{43}\z/)
    end

    def issue(user:, callback_url:, state:, challenge:)
      validate_request!(callback_url: callback_url, state: state, challenge: challenge)
      verified_user!(user&.unique_session_id)
      code = SecureRandom.hex(32)
      value = {
        "session_token" => user.unique_session_id,
        "callback_url" => callback_url,
        "challenge" => challenge
      }
      unless @cache.write(cache_key(code), value, unless_exist: true, expires_in: @settings.handoff_ttl_seconds.seconds)
        raise Unavailable, "Could not store staff handoff"
      end
      code
    end

    def authenticate_client!(credential)
      validate_configuration!
      secret = ENV["DROOM_AUTH_SECRET"].presence || Settings.auth&.secret
      raise ConfigurationError, "DROOM_AUTH_SECRET is required" unless secret.is_a?(String) && secret.present?

      expected = OpenSSL::HMAC.hexdigest("SHA256", secret, "csw-staff-authentication-v1")
      unless credential.is_a?(String) && ActiveSupport::SecurityUtils.secure_compare(expected, credential)
        raise Invalid, "Invalid staff authentication client"
      end
    end

    def redeem(code:, callback_url:, verifier:)
      validate_configuration!
      raise Invalid, "Invalid handoff code" unless code.is_a?(String) && code.match?(/\A[0-9a-f]{64}\z/)
      raise Invalid, "Invalid code verifier" unless verifier.is_a?(String) && verifier.match?(/\A[0-9a-f]{64}\z/)

      value = @cache.read(cache_key(code))
      unless value.is_a?(Hash) && value["challenge"].is_a?(String) && value["session_token"].is_a?(String)
        raise Invalid, "Handoff expired or unavailable"
      end
      challenge = Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false)
      unless value["callback_url"] == callback_url &&
          callback_url == configured_callback_url &&
          @settings.allowed_csw_callback_urls.include?(callback_url) &&
          ActiveSupport::SecurityUtils.secure_compare(value.fetch("challenge"), challenge)
        raise Invalid, "Handoff does not match this browser"
      end

      # The replay claim must be atomic across all Data Room workers.
      unless @cache.write("#{cache_key(code)}:used", true, unless_exist: true, expires_in: 2.minutes)
        raise Invalid, "Handoff already redeemed"
      end
      @cache.delete(cache_key(code))
      identity(value.fetch("session_token"))
    end

    def identity(session_token)
      validate_configuration!
      user = verified_user!(session_token)
      origin = validated_origin(ENV["DROOM_URL"].presence || Settings.url)
      unless @settings.allowed_croucher_origins.include?(origin)
        raise ConfigurationError, "DROOM_URL origin is not approved"
      end
      {
        "session_token" => user.unique_session_id,
        "profile" => {
          "display_name" => user.colloquial_name.to_s,
          "account_url" => "#{origin}/users/#{ERB::Util.url_encode(user.uid)}/edit",
          "profile_image_url" => user.image.attached? ? user.image.url : nil
        }
      }
    end

    def sign_out(session_token)
      validate_configuration!
      unless session_token.is_a?(String) && session_token.present? && session_token.bytesize <= 512
        raise Invalid, "Staff session is missing"
      end
      user = @users.undeleted.find_by(unique_session_id: session_token)
      if user
        unless user.admin? || user.staff? || user.permitted?("csw.login") ||
            user.permitted?("csw.helper") || user.permitted?("main2.admin")
          raise Invalid, "Croucher staff permission is required"
        end
        # Invalidate both central browser sessions and signed satellite cookies.
        unless user.reset_session_ids!
          raise Unavailable, "Could not sign out the Croucher staff session"
        end
      end
      { "signed_out" => true }
    end

    def personal_attendee(session_token)
      validate_personal_attendee!
      user = verified_user!(session_token)
      {
        "uid" => user.uid,
        "email" => user.email,
        "given_name" => user.given_name.to_s,
        "family_name" => user.family_name.to_s
      }
    end

    private

    def validate_personal_attendee!
      validate_configuration!
      raise Disabled, "CSW personal attendee access is disabled" unless
        @settings&.personal_attendee_enabled == true
    end

    def verified_user!(session_token)
      raise Invalid, "Staff session is missing" unless session_token.is_a?(String) && session_token.present? && session_token.bytesize <= 512

      user = @users.undeleted.find_by(unique_session_id: session_token)
      unless user&.active_for_authentication? &&
          (!user.last_request_at || !user.timedout?(user.last_request_at))
        raise Invalid, "Staff session expired or revoked"
      end
      unless user.admin? || user.staff? || user.permitted?("csw.login") || user.permitted?("csw.helper") || user.permitted?("main2.admin")
        raise Invalid, "Croucher staff permission is required"
      end
      user
    end

    def validate_configuration!
      raise Disabled, "CSW staff login is disabled" unless @settings&.staff_login_enabled == true
      ttl = @settings.handoff_ttl_seconds
      unless ttl.is_a?(Integer) && ttl.between?(1, 60)
        raise ConfigurationError, "Staff handoff lifetime must be 1 to 60 seconds"
      end
      origins = @settings.allowed_croucher_origins
      callbacks = @settings.allowed_csw_callback_urls
      unless origins.is_a?(Array) && origins.any? && callbacks.is_a?(Array) && callbacks.any?
        raise ConfigurationError, "Staff authentication allowlists are required"
      end
      origins.each { |origin| validated_origin(origin, exact: true) }
      callbacks.each do |url|
        uri = URI.parse(url.to_s)
        unless url.is_a?(String) && uri.is_a?(URI::HTTPS) && uri.host.present? && !uri.host.include?("*") &&
            !uri.userinfo && !uri.fragment && !uri.query
          raise ConfigurationError, "Staff callbacks must be exact HTTPS URLs"
        end
      end
      unless callbacks.include?(configured_callback_url)
        raise ConfigurationError, "CSW_DASHBOARD_URL callback is not approved"
      end
    rescue URI::InvalidURIError
      raise ConfigurationError, "Invalid staff authentication URL"
    end

    def validated_origin(value, exact: false)
      uri = URI.parse(value.to_s)
      unless value.is_a?(String) && uri.is_a?(URI::HTTPS) && uri.host.present? && !uri.host.include?("*") &&
          !uri.userinfo && !uri.query && !uri.fragment && ["", "/"].include?(uri.path)
        raise ConfigurationError, "Croucher authentication origin must use HTTPS"
      end
      origin = "#{uri.scheme}://#{uri.host}#{uri.port == 443 ? "" : ":#{uri.port}"}"
      raise ConfigurationError, "Croucher origin must be exact" if exact && value != origin
      origin
    rescue URI::InvalidURIError
      raise ConfigurationError, "Invalid Croucher origin"
    end

    def cache_key(code)
      "csw_staff_authentication:v1:#{code}"
    end

    def configured_callback_url
      origin = validated_origin(ENV["CSW_DASHBOARD_URL"], exact: true)
      "#{origin}/api/csw/staff-authentication/callback"
    end
  end
end
