Rails.application.routes.draw do
  devise_for :users, controllers: { sessions: "users/sessions" }

  resources :users, only: %i[index new create edit update]
  resource :settings, only: %i[edit update]
  resource :integrations, only: %i[edit update], controller: "integrations" do
    post "test/:provider", action: :test_connection, on: :collection
  end

  authenticated :user do
    root to: "bento_chat#show", as: :authenticated_root
  end

  root to: "home#index"

  get "/home", to: "home#index", as: :home

  post "/v1/chat/completions", to: "bento_chat#create"
  post "/v1/chat/transcribe", to: "bento_chat#transcribe"
  post "/v1/chat/look", to: "bento_chat#look"
  get "/v1/chat/messages", to: "bento_chat#messages"
  get "/v1/chat/status", to: "bento_chat#status"
  get "/v1/chat/world", to: "bento_chat#world"
  get "/v1/chat/speech", to: "bento_chat#speech"
  get "/v1/chat/files", to: "bento_chat#files"
  post "/v1/chat/files", to: "bento_chat#upload"
  get "/v1/chat/files/:id/download", to: "bento_chat#download"
  get "/v1/chat/memory-mode", to: "bento_chat#memory_mode"
  post "/v1/chat/memory-mode", to: "bento_chat#set_memory_mode"

  # Pedro's random-track button on the console. NOT a chat endpoint and NOT one
  # of Bento's tools: it is his control, and it never enters her manifest.
  # `stop` is a mode flag rather than a path so there is exactly one action and
  # one shape of request -- nothing here can name a process or a path.
  post "/v1/chat/music/random", to: "music_random#show"

  # Terminal access for bin/bento. A bearer credential, minted and revoked by the
  # person it belongs to -- Token.where(user_id: current_user.id) in every action,
  # so the policy's blanket true cannot reach another user's tokens.
  get "/v1/chat/tokens", to: "tokens#index"
  post "/v1/chat/tokens", to: "tokens#create"
  delete "/v1/chat/tokens/:id", to: "tokens#destroy"


  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check
end
