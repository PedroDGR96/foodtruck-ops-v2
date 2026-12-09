require_relative "base"

module LmStudio
  class Client < Base
    CHAT_PATH = "v1/chat/completions"

    attr_reader :base_url, :read_timeout

    def initialize(base_url: ENV.fetch("LM_STUDIO_URL", LmStudio::DEFAULT_URL),
                   read_timeout: LmStudio::DEFAULT_TIMEOUT)
      @base_url = base_url
      @read_timeout = read_timeout
    end

    # Returns an LmStudio::Response; never raises for upstream failures. HTTP
    # error bodies (e.g. the engine's transient "mi50: at concurrency limit"
    # 502) pass through with their status; transport failures map to a 502.
    def chat(payload)
      uri = URI.join("#{base_url}/", CHAT_PATH)

      request = Net::HTTP::Post.new(uri)
      request["Content-Type"] = "application/json"
      request["Accept"] = "application/json"
      request.body = JSON.generate(payload)

      response = Net::HTTP.start(uri.host, uri.port,
                                 open_timeout: read_timeout,
                                 read_timeout: read_timeout,
                                 write_timeout: read_timeout,
                                 use_ssl: uri.scheme == "https") do |http|
        http.request(request)
      end

      LmStudio::Response.new(response.code.to_i, parse_body(response.body))
    rescue StandardError => e
      LmStudio::Response.new(
        502,
        { "error" => { "message" => "upstream unavailable: #{e.message}" } }
      )
    end

    private

    def parse_body(body)
      JSON.parse(body)
    rescue JSON::ParserError
      body
    end
  end
end
