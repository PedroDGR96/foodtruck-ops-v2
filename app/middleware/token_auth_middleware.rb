class TokenAuthMiddleware
  AUTH_SCHEME = "Bearer"

  def initialize(app)
    @app = app
  end

  def call(env)
    raw = bearer_token(env)
    return @app.call(env) unless raw

    token = authenticate(raw)
    return unauthorized unless token

    user = User.unscoped.find_by(id: token.user_id)
    return unauthorized unless user&.active_for_authentication?

    token.touch_last_used!

    # Hand the credential forward, not just the identity. Session auth has no
    # scope to enforce; a bearer does, and without this the scope on the token
    # is unreadable by anything downstream.
    env["bento.token"] = token
    env["warden"].set_user(user, scope: :user, store: false, run_callbacks: false)
    @app.call(env)
  end

  private

  def bearer_token(env)
    header = env["HTTP_AUTHORIZATION"].to_s
    return unless header.start_with?("#{AUTH_SCHEME} ")

    header.delete_prefix("#{AUTH_SCHEME} ").strip.presence
  end

  # Returns the Token record, not the user: the caller needs the credential
  # itself so the token's own scope can be enforced downstream.
  def authenticate(raw)
    token = Token.authenticate(raw)
    return nil unless token&.active? && !token.expired?

    token
  end

  def unauthorized
    [ 401, { "content-type" => "application/json", "www-authenticate" => AUTH_SCHEME }, [ { error: "invalid token" }.to_json ] ]
  end
end
