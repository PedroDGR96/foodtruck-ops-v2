class TokensController < ApplicationController
  layout nil

  # Bearer-minted-from-terminal token management is an API surface like
  # bento_chat#create/#transcribe: JSON clients (bin/bento) post without a
  # CSRF token and authenticate via Bearer or session. Case-insensitive match
  # on the Authorization header + json_request? keep form-encoded cross-site
  # POSTs from reaching issue_token.
  skip_before_action :verify_authenticity_token, only: %i[create destroy]

  def index
    authorize :token, :index?

    tokens = Token.where(user_id: current_user.id).order(created_at: :desc)
    render json: tokens.map { |token| token_json(token) }
  end

  def create
    authorize :token, :create?

    return render_unsupported_media_type unless json_request?

    scope = params[:scope].to_s.presence || "writer"
    name = params[:name].to_s.presence || "terminal"
    token, raw = Token.issue!(user: current_user, scope: scope, name: name)

    render json: token_json(token).merge("token" => raw), status: :created
  rescue ActiveRecord::RecordInvalid => e
    render json: { "error" => { "message" => e.record&.errors&.full_messages&.to_sentence.presence || "invalid token" } },
           status: :unprocessable_entity
  end

  def destroy
    authorize :token, :destroy?

    token = Token.where(user_id: current_user.id).find_by(id: params[:id])
    return head :not_found unless token

    token.update!(active: false)
    head :no_content
  end

  private

  def token_json(token)
    {
      "id" => token.id,
      "name" => token.name,
      "scope" => token.scope,
      "active" => token.active?,
      "created_at" => token.created_at,
      "last_used_at" => token.last_used_at,
      "expires_at" => token.expires_at
    }
  end

  def json_request?
    request.media_type == "application/json"
  end

  def render_unsupported_media_type
    render json: { "error" => { "message" => "content-type must be application/json" } }, status: :unsupported_media_type
  end
end
