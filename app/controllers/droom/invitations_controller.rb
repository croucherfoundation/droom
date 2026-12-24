module Droom
  class InvitationsController < Droom::DroomController
    respond_to :js, :html
    
    load_and_authorize_resource :event, :class => Droom::Event
    load_and_authorize_resource :invitation, :through => :event, :class => Droom::Invitation
    before_action :authorize_screening_audience_change, only: [:new, :create, :destroy]
    before_action :require_meeting_invitation, only: [:accept, :refuse, :toggle]

    def destroy
      @invitation.destroy
      head :ok
    end
    
    def index
      @event = Droom::Event.find(params[:event_id])
      render :partial => 'droom/events/invitations'
    end
    
    def new
      respond_with @invitation
    end
    
    def create
      if @invitation.update(invitation_params)
        render :partial => "created"
      else
        respond_with @invitation
      end
    end
    
    def accept
      @invitation.update_attribute(:response, 2)
      if params[:event_invitation]
        @event = @invitation.event
        @event_invitation = Droom::Invitation.where(user_id: current_user.id, event_id: @event.id).first if @event
        render :partial => "droom/events/event_invitation"
      else
        render :partial => "droom/invitations/invitation"
      end
    end

    def refuse
      @invitation.update_attribute(:response, 0)
      if params[:event_invitation]
        @event = @invitation.event
        @event_invitation = Droom::Invitation.where(user_id: current_user.id, event_id: @event.id).first if @event
        render :partial => "droom/events/event_invitation"
      else
        render :partial => "droom/invitations/invitation"
      end
    end

    def toggle
      @invitation.update_attribute(:response, @invitation.response == 0 ? 2 : 0)
      render :partial => "droom/invitations/invitation"
    end

  protected

    def require_meeting_invitation
      head :forbidden if @event.event_type&.slug == "screening" || @invitation.user_id != current_user.id
    end

    def authorize_screening_audience_change
      authorize! :update, @event if @event.event_type&.slug == "screening"
    end
    
    def invitation_params
      params.require(:invitation).permit(:event_id, :user_id)
    end

  end
end
