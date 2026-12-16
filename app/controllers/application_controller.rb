class ApplicationController < ActionController::Base
  include Pundit::Authorization

  before_action :authenticate_user!

  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes

  after_action :verify_authorized, unless: :skip_pundit_verification?

  rescue_from Pundit::NotAuthorizedError, with: :user_not_authorized

  private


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
