module Droom
  class CswAttendeeIdentitiesController < ActionController::Base
    include Devise::Controllers::Helpers

    protect_from_forgery with: :exception
    skip_forgery_protection only: :resolve
    prepend_before_action :require_feature!
    around_action :with_link_locale

    def resolve
      render json: identity.resolve(params[:token])
    end

    def show
      @context = identity.pending(params[:code])
      @code = params[:code]
      return redirect_to("/users/sign_in?#{URI.encode_www_form(backto: request.fullpath)}") unless central_user
      render :show, layout: false
    end

    def complete
      identity.complete(code: params[:code], user: central_user)
      render :complete, layout: false
    end

    private

    def identity
      @identity ||= CswAttendeeIdentity.new
    end

    def central_user
      @central_user ||= begin
        user = warden.authenticate(scope: :user)
        unless user
          cookie = Droom::AuthCookie.new(cookies)
          user = Droom::User.undeleted.find_by(unique_session_id: cookie.token) if cookie.valid? && cookie.fresh?
        end
        user
      end
    end

    def with_link_locale(&block)
      locale = %w[en zh].include?(params[:locale]) ? params[:locale] : I18n.default_locale
      I18n.with_locale(locale, &block)
    end

    def require_feature!
      response.headers["Cache-Control"] = "private, no-store"
      response.headers["Referrer-Policy"] = "no-referrer"
      head :not_found unless Settings.csw_authentication&.identity_linking_enabled == true
    end

    rescue_from CswAttendeeIdentity::Refused do |error|
      Rails.logger.warn "CSW identity linking refused: #{error.message}"
      render plain: error.message, status: :conflict
    end

    rescue_from CswAttendeeIdentity::Unavailable, ActiveRecord::RecordInvalid do |error|
      Rails.logger.error "CSW identity linking failed (#{error.class.name})"
      render plain: "Account linking is unavailable. Please return to CSW and try Apply again.", status: :service_unavailable
    end

    # dashboard_client is loaded only when the flagged link completion is invoked.
    rescue_from "DashboardClient::AttendeeLink::Refused" do |error|
      Rails.logger.warn "CSW identity linking refused: #{error.message}"
      render plain: error.message, status: :conflict
    end

    rescue_from "DashboardClient::AttendeeLink::Unavailable" do |error|
      Rails.logger.error "CSW identity linking failed: #{error.message}"
      render plain: "Account linking is unavailable. Please return to CSW and try Apply again.", status: :service_unavailable
    end
  end
end
