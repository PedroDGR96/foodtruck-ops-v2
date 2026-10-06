# Rack middleware guarding upload endpoints from oversized request bodies before
# Rails/ActionDispatch parses multipart params (who would otherwise buffer the
# whole body into a tempfile before a size check ever runs). Content-Length is
# checked cheaply here; the model + controller size validations remain the
# authoritative second line of defense.
require "stringio"

class RequestBodyLimiter
  JSON = { "content-type" => "application/json" }.freeze
  CHUNK_BYTES = 16.kilobytes

  def initialize(app, limit:, paths:, limits: nil)
    @app = app
    @limit = limit
    @limits = limits
    @paths = paths
  end

  def call(env)
    return too_large if limited_endpoint?(env) && declared_body_too_large?(env)
    return too_large if limited_endpoint?(env) && buffered_body_too_large?(env)

    @app.call(env)
  end

  private

  def limit_for(env)
    configured = @limits ? @limits.fetch(env["PATH_INFO"], @limit) : @limit
    configured.respond_to?(:call) ? configured.call : configured
  end

  def limited_endpoint?(env)
    @paths.include?(env["PATH_INFO"]) && env["REQUEST_METHOD"] == "POST"
  end

  def declared_body_too_large?(env)
    length = env["CONTENT_LENGTH"]
    return false if length.blank? || chunked?(env)

    length.to_i > limit_for(env)
  end

  def chunked?(env)
    env["HTTP_TRANSFER_ENCODING"].to_s.downcase.split(",").map(&:strip).include?("chunked")
  end

  def buffered_body_too_large?(env)
    input = env["rack.input"]
    return false unless input

    body = +"".b
    loop do
      remaining = limit_for(env) - body.bytesize + 1
      break if remaining <= 0

      chunk = input.read([ CHUNK_BYTES, remaining ].min)
      break if chunk.nil? || chunk.empty?

      body << chunk.b
      return true if body.bytesize > limit_for(env)
    end

    env["rack.input"] = StringIO.new(body)
    env["CONTENT_LENGTH"] = body.bytesize.to_s
    false
  ensure
    input&.close
  end

  def too_large
    [ 413, JSON, [ { error: "request body too large" }.to_json ] ]
  end
end
