module Droom
  class CswStaffAuthenticationsController < ActionController::Base
    include Devise::Controllers::Helpers

    skip_forgery_protection only: [:redeem, :verify, :sign_out, :personal_attendee]
    before_action :private_response
    before_action :require_feature!
    rescue_from CswStaffAuthentication::Disabled, with: :disabled
    rescue_from CswStaffAuthentication::Invalid, with: :invalid
    rescue_from CswStaffAuthentication::ConfigurationError, CswStaffAuthentication::Unavailable, with: :unavailable

    def authorize
      @callback = params[:callback_url]
      @state = params[:state]
      authentication.validate_request!(callback_url: @callback, state: @state, challenge: params[:challenge])
      @callback_validated = true
      user = warden.authenticate(scope: :user)
      unless user
        cookie = Droom::AuthCookie.new(cookies)
        user = Droom::User.undeleted.find_by(unique_session_id: cookie.token) if cookie.valid? && cookie.fresh?
      end
      return redirect_result(error: "login_required") unless user

      code = authentication.issue(user: user, callback_url: @callback, state: @state, challenge: params[:challenge])
      redirect_result(code: code)
    end

    def redeem
      authenticate_client!
      render json: authentication.redeem(code: params[:code], callback_url: params[:callback_url], verifier: params[:verifier])
    end

    def verify
      authenticate_client!
      render json: authentication.identity(params[:session_token])
    end

    def sign_out
      authenticate_client!
      render json: authentication.sign_out(params[:session_token])
    end

    def personal_attendee
      authenticate_client!
      render json: authentication.personal_attendee(params[:session_token])
    end

    private

    def authentication
      @authentication ||= CswStaffAuthentication.new
    end

    def authenticate_client!
      header = request.headers["Authorization"].to_s
      raise CswStaffAuthentication::Invalid, "Missing staff authentication client" unless header.start_with?("Bearer ")
      authentication.authenticate_client!(header.delete_prefix("Bearer "))
    end

    def require_feature!
      return if Settings.csw_authentication&.staff_login_enabled == true
      render json: { code: "staff_login_disabled", error: "CSW staff login is disabled" }, status: :not_found
    end

    def redirect_result(**values)
      redirect_to "#{@callback}?#{URI.encode_www_form(values.merge(state: @state))}", allow_other_host: true
    end

    def private_response
      response.headers["Cache-Control"] = "private, no-store"
      response.headers["Referrer-Policy"] = "no-referrer"
    end

    def disabled(error)
      render json: { code: "staff_login_disabled", error: error.message }, status: :not_found
    end

    def invalid(error)
      Rails.logger.warn "CSW staff authentication rejected: #{error.message}"
      if action_name == "authorize" && @callback_validated
        redirect_result(error: "staff_authentication_rejected")
      else
        render json: { code: "invalid_staff_authentication", error: error.message }, status: :unauthorized
      end
    end

    def unavailable(error)
      Rails.logger.error "CSW staff authentication unavailable: #{error.message}"
      render json: { code: "staff_authentication_unavailable", error: "Croucher sign-in is unavailable. Please try again." }, status: :service_unavailable
    end
  end
end
