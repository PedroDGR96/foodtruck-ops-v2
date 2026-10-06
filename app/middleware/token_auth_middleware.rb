class TokenAuthMiddleware
  AUTH_SCHEME = "Bearer"

  def initialize(app)
    @app = app
  end

  def call(env)
    token = bearer_token(env)
    return @app.call(env) unless token

    user = authenticate(token)
    return unauthorized unless user

    env["warden"].set_user(user, scope: :user, store: false, run_callbacks: false)
    @app.call(env)
  end

  private

  def bearer_token(env)
    header = env["HTTP_AUTHORIZATION"].to_s
    return unless header.start_with?("#{AUTH_SCHEME} ")

    header.delete_prefix("#{AUTH_SCHEME} ").strip.presence
  end

  def authenticate(raw)
    token = Token.authenticate(raw)
    return unless token&.active? && !token.expired?

    token.touch_last_used!
    user = User.unscoped.find_by(id: token.user_id)
    user.presence&.active_for_authentication? ? user : nil
  end

  def unauthorized
    [ 401, { "content-type" => "application/json", "www-authenticate" => AUTH_SCHEME }, [ { error: "invalid token" }.to_json ] ]
  end
end
