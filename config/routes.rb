Droom::Engine.routes.draw do

  root to: "dashboard#index"
  get "/dashboard" => "dashboard#index", :as => :dashboard

  get "/csw/staff-authentication/authorize", to: "csw_staff_authentications#authorize"
  post "/api/csw/staff-authentication/redeem", to: "csw_staff_authentications#redeem"
  post "/api/csw/staff-authentication/verify", to: "csw_staff_authentications#verify"
  post "/api/csw/staff-authentication/sign_out", to: "csw_staff_authentications#sign_out"
  post "/api/csw/staff-authentication/personal_attendee", to: "csw_staff_authentications#personal_attendee"
  post "/api/csw/attendee-identity", to: "csw_attendee_identities#resolve"
  get "/csw/account-link", to: "csw_attendee_identities#show"
  post "/csw/account-link", to: "csw_attendee_identities#complete"

  match '/suggestions'  => 'suggestions#index', as: "suggestions", via: [:get, :options]
  match '/suggestions/:type'  => 'suggestions#index', via: [:get, :options]

  namespace :api, defaults: {format: 'json'}, constraints: {format: /(json|xml)/} do

    #post '/reindex_user' => 'users#reindex_user', as: 'reindex'
    #post '/users/:uid/reindex' => 'users#reindex', as: 'reindex'
    resources :addresses
    resources :emails, only: [:show, :index, :create, :update, :destroy]
    resources :users do
      post 'reindex', on: :member, as: :reindex
      post 'check_valid_password', on: :member, as: :check_valid_password
      put 'upload_profile_image', on: :member, as: :upload_profile_image
      put 'update_contact',  on: :member, as: :update_contact
      get "whoami" , on: :collection, as: :whoami
      get "authenticable", on: :member, as: :authenticable
      put 'account_update', on: :member, as: :account_update
      put 'account_setting_update', on: :member, as: :account_setting_update
      get 'send_otp', on: :member, as: :send_otp
      post 'verify_otp', on: :member, as: :verify_otp
      get  'remove_profile', on: :member, as: :remove_profile
      get 'sync_profile_image', on: :member, as: :sync_profile_image
      get 'validate_email', on: :member, as: :validate_email
      get :accounts, on: :collection
      get :eligible_event_admins, on: :collection
      get :eligible_event_staff, on: :collection
      delete 'remove_reviewer_group', on: :member, as: :remove_reviewer_group
    end
    put "update_timezone" => 'users#update_timezone', as: 'update_timezone'
    resources :events do
      collection do
        get :calendar
      end
      resources :invitations, only: [:index, :create, :destroy]
    end
    resources :venues
    resources :images
    resources :videos
    resources :pages
    resources :tags
    resources :organisations do
      post :register, on: :collection
    end
    resources :documents, only: [:show]
    resources :folders, only: [:show] do
      member do
        get :children
        get :documents
        get :all_documents
      end
    end

    devise_scope :user do
      post '/users/sign_up', to: 'users/registrations#create', as: :sign_up
      get '/users/registrations/confirm' => 'users/confirmations#show', as: :user_confirmation
      post '/users/confirmations/resend' => 'users/confirmations#create', as: :resend_confirmation
      post '/users/passwords' => 'users/passwords#create', as: :password

      get '/users/passwords/confirm' => 'users/passwords#confirm', as: :confirm_password
      put '/users/passwords/update' => 'users/passwords#update_password', as: :update_password
    end

    namespace :ex do
      resources :images
      resources :groups, only: [:index]
      get '/users/suggest/', to: 'users#suggest', as: :suggest_user
      get '/users/profile/', to: 'users#profile', as: :user_profile
    end

  end

  devise_for :users,
             class_name: 'Droom::User',
             module: :devise,
             skip: :registrations,
             controllers: {
               confirmations: 'droom/users/confirmations',
               sessions: 'droom/users/sessions',
               passwords: 'droom/users/passwords',
               registrations: 'droom/users/registrations',
               unlocks: 'droom/users/unlocks'
             }


  devise_scope :user do
    get "/users/expired_reset_password_token" => "users/passwords#expired_reset_password_token", as: :expired_reset_password_token
    get "/signup" => "users/registrations#new", as: :signup
    post '/register' => 'users/registrations#create', as: :register
    get "/users/registrations/confirm" => "users/registrations#confirm", as: :confirm_registration
    get "/users/:id/welcome/:confirmation_token" => "users/confirmations#show", as: :welcome
    patch "/users/:id/confirm" => "users/confirmations#update", as: :confirm_password
    get "/users/passwords/show" => "users/passwords#show", as: :show_confirmation
    get "/users/passwords/completed" => "users/passwords#completed", as: :complete_confirmation
    get "/users/suggest" => "users#suggest", as: :suggest_user

    # droom_client authentication calls
    post '/api/users/sign_in' => 'api/sessions#create', as: :api_sign_in
    delete '/api/users/sign_out' => 'api/sessions#destroy', as: :api_sign_out
    get '/api/authenticate/:tok' => 'api/sessions#authenticate', as: 'authenticate'
    get '/api/deauthenticate/:tok' => 'api/sessions#deauthenticate', as: 'deauthenticate'
    get '/api/users/authenticable/:id' => 'api/users#authenticable', as: 'authenticable'

  end

  get '/users/check_email' => "users#check_email", as: "check_email"

  resources :helps

  resources :pages do
    put :publish, on: :member
  end

  resources :services do
    resources :permissions
  end

  resources :preferences
  resources :invitations
  resources :memberships
  resources :scraps
  resources :enquiries do
    get "test", on: :collection
  end

  resources :calendars, only: [:show]
  resources :events do
    collection do
      get :calendar
      get :past
      get "subscribe/:tok", action: "subscribe", as: :subscribe
    end
    member do
      get :show_compiled_file, path: "show-compiled-file"
      match :compile_pdf_selection, to: "events#compile_pdf_selection", via: [:get, :post], path: "compile-pdf-selection"
      get :compile_pdf, path: "compile-pdf"
      post :upload_pdf, path: "upload-pdf"
      post :generate_pdf, path: "generate-pdf"
      get :download_pdf, path: "download-pdf"
      post :build_compile_pdf, path: "build-compile-pdf"
      delete :delete_pdf, path: "delete-pdf"
    end
    resources :invitations do
      member do
        put :accept
        put :refuse
        put :toggle
      end
    end
    resources :group_invitations
    resources :documents
    resources :agenda_categories
  end
  resources :single_documents do
    member do
      get :serve_pdf
    end
  end

  resources :thumbnails do
    collection do
      put :reposition
      delete :batch_destroy
    end
  end

  resources :documents do
    get "suggest", on: :collection
    put "reposition", on: :member
    get "scan_status", on: :member
  end

  resources :folders do
    get "dropbox", on: :member, as: :dropbox
    get "move_folder", on: :member
    put "moved", on: :member
    put "reposition", on: :member
    resources :documents
    resources :folders
  end

  resources :shares, only: [:create, :destroy, :show] do
    get :recipients, on: :collection
  end
  resources :favourites, only: [:create, :destroy]

  resources :links

  get "child_folders" => "folders#child_folders"

  resources :organisations do
    resources :users
    collection do
      get :pending
    end
    member do
      get :approve
      get :disapprove
      put :merge
    end
  end

  resources :users do
    get "activity" => "users#activity", as: :activity
    match :account_setting_update, via: [:put, :patch], on: :member
    get :preferences, on: :member, as: :preferences
    put :preference, on: :member, as: :set_preference
    get :download, on: :collection
    get :admin, on: :collection
    get :search, on: :collection
    put :setup, on: :collection
    put :reinvite, on: :member
    put :merge, on: :member
    # put "/subsume/:other_id" => "users#subsume", as: 'subsume'
    resources :events
    resources :emails
    resources :phones
    resources :addresses
  end

  resources :groups do
    match :reposition, to: "groups#reposition", via: [:get, :post], path: "reposition", on: :collection
    resources :memberships
    resources :group_permissions do
      post :upsert, on: :collection
      delete :delete_by_ids, on: :collection, as: :delete
    end
  end

  resources :event_types, path: "event-types"
  resources :venues

  resources :dropbox_tokens do
    get "/register", on: :collection, action: :create
  end

  put "/set_password" => "users#set_password", as: :set_my_password
  put "/set_organisation" => "users#set_organisation", as: :set_my_organisation
  get "/enquire" => "enquiries#new", as: :enquire
  get "/noticeboard" => "scraps#index", as: :noticeboard
  get "/profile" => "users#edit", as: :profile, defaults: {view: "profile"}
  get "/page/:slug" => "pages#published", as: :published_page, defaults: {format: "html"}
  get "/verify_email" => "email_verifications#show", as: :verify_email

end
