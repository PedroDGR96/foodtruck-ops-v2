class ApplicationController < ActionController::Base
  include Pundit::Authorization

  before_action :authenticate_user!
  before_action :enforce_token_scope

  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes

  after_action :verify_authorized, unless: :skip_pundit_verification?

  rescue_from Pundit::NotAuthorizedError, with: :user_not_authorized

  private

  # `scope` on a token used to be recorded and then never consulted: the
  # middleware handed warden a hardcoded `:user` scope and the stored value was
  # decorative, so a `reader` token could POST exactly what an `admin` one could.
  # Read verbs now need at least `reader`, anything mutating needs `writer`.
  #
  # Session (browser) requests carry no token and are deliberately untouched --
  # these scopes describe a machine credential, not what a signed-in human may
  # do.
  def enforce_token_scope
    token = request.env["bento.token"]
    return if token.nil?

    required = request.get? || request.head? ? "reader" : "writer"
    return if Token.sufficient?(token.scope, required)

    respond_to do |format|
      format.json { render json: { error: "token scope '#{token.scope}' cannot #{required}", required_scope: required }, status: :forbidden }
      format.any { head :forbidden }
    end
  end

  def skip_pundit_verification?
    devise_controller? || response.status == 403
  end

  def user_not_authorized
    respond_to do |format|
      format.html { render "errors/forbidden", status: :forbidden }
      format.json { head :forbidden }
    end
  end
end
