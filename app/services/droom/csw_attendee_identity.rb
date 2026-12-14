require "digest"
require "openssl"
require "securerandom"
require "uri"

module Droom
  class CswAttendeeIdentity
    class Refused < StandardError; end
    class Unavailable < StandardError; end

    def initialize(settings: Settings.csw_authentication, cache: Rails.cache, users: Droom::User)
      @settings, @cache, @users = settings, cache, users
    end

    def resolve(token)
      enabled!
      payload = verifier.verified(token.to_s, purpose: "csw-attendee-identity")
      unless payload.is_a?(Hash) && payload["confirmed"] == true &&
          payload["attendee_id"].is_a?(String) && payload["attendee_id"].match?(/\A[1-9]\d*\z/) &&
          payload["email"].is_a?(String) && payload["email"].match?(URI::MailTo::EMAIL_REGEXP) &&
          payload["audience"] == origin && payload["jti"].to_s.match?(/\A[0-9a-f]{64}\z/)
        raise Refused, "Invalid attendee ownership proof"
      end
      unless @cache.write("csw_attendee_identity:proof:#{payload.fetch('jti')}", true, unless_exist: true, expires_in: 2.minutes)
        raise Refused, "Attendee proof has already been used"
      end
      uid = payload["user_uid"]
      unless uid.nil? || uid == "" || (uid.is_a?(String) && uid == uid.strip && uid.present? && uid.bytesize <= 255)
        raise Refused, "Linked account needs review"
      end
      if uid.present?
        user = @users.undeleted.find_by(uid: uid)
        raise Refused, "Linked account is unavailable" unless user && user.uid == uid && user.confirmed? && user.active_for_authentication?
        return { status: "ready", uid: user.uid }
      end

      with_email_lock(payload.fetch("email")) do
        candidates = @users.from_email(payload.fetch("email")).distinct.limit(2).to_a
        raise Refused, "Multiple Croucher identities need review" if candidates.size > 1
        if candidates.one?
          code = SecureRandom.hex(32)
          context = payload.slice("attendee_id", "email").merge("uid" => candidates.first.uid)
          unless @cache.write(link_key(code), context, unless_exist: true, expires_in: 10.minutes)
            raise Unavailable, "Could not store account-link request"
          end
          { status: "link_required", authorization_url: "#{origin}/csw/account-link?code=#{code}" }
        else
          user = @users.create!(
            email: payload.fetch("email"), given_name: payload["given_name"], family_name: payload["family_name"],
            confirmed: true, defer_confirmation: true, user_group: "applicants"
          )
          { status: "ready", uid: user.uid }
        end
      end
    end

    def pending(code)
      enabled!
      raise Refused, "Invalid account-link request" unless code.is_a?(String) && code.match?(/\A[0-9a-f]{64}\z/)
      context = @cache.read(link_key(code))
      raise Refused, "Account-link request has expired. Please try Apply again." unless context.is_a?(Hash)
      context
    end

    def complete(code:, user:)
      context = pending(code)
      unless user && user.uid == context.fetch("uid") && user.confirmed? && user.active_for_authentication? &&
          (!user.last_request_at || !user.timedout?(user.last_request_at)) &&
          @users.from_email(context.fetch("email")).distinct.pluck(:uid) == [user.uid]
        raise Refused, "Sign in to the Croucher account matching your CSW email address."
      end
      unless @cache.write("#{link_key(code)}:used", true, unless_exist: true, expires_in: 11.minutes)
        raise Refused, "This account-link request has already been used"
      end
      require "dashboard_client/attendee_link"
      DashboardClient::AttendeeLink.complete(
        attendee_id: context.fetch("attendee_id"), email: context.fetch("email"), uid: user.uid
      )
      @cache.delete(link_key(code))
    end

    private

    def enabled!
      raise Refused, "Identity linking is disabled" unless @settings&.identity_linking_enabled == true
    end

    def origin
      value = ENV["DROOM_URL"].to_s.delete_suffix("/")
      uri = URI.parse(value)
      origins = @settings.allowed_croucher_origins
      unless uri.is_a?(URI::HTTPS) && uri.host && !uri.userinfo && !uri.query && !uri.fragment &&
          uri.path.empty? && origins.is_a?(Array) && origins.include?(value)
        raise Unavailable, "DROOM_URL is not an approved HTTPS origin"
      end
      value
    rescue URI::InvalidURIError
      raise Unavailable, "DROOM_URL is invalid"
    end

    def verifier
      secret = ENV["DROOM_AUTH_SECRET"].presence || Settings.auth&.secret
      raise Unavailable, "Shared authentication is not configured" if secret.blank?
      ActiveSupport::MessageVerifier.new(OpenSSL::HMAC.digest("SHA256", secret, "csw-attendee-identity-v1"),
        digest: "SHA256", serializer: JSON)
    end

    def link_key(code)
      "csw_attendee_identity:link:#{code}"
    end

    def with_email_lock(email)
      @users.connection_pool.with_connection do |connection|
        name = connection.quote("csw_identity_#{Digest::SHA256.hexdigest(email.downcase)[0, 40]}")
        raise Unavailable, "Account setup is busy. Please try again." unless connection.select_value("SELECT GET_LOCK(#{name}, 5)").to_i == 1
        begin
          yield
        ensure
          connection.execute("SELECT RELEASE_LOCK(#{name})")
        end
      end
    end
  end
end
