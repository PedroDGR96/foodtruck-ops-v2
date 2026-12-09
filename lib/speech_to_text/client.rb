require_relative "base"

module SpeechToText
  class Client < Base
    INFERENCE_PATH = "inference"

    attr_reader :base_url, :read_timeout

    def initialize(base_url: ENV.fetch("STT_URL", SpeechToText::DEFAULT_URL),
                   read_timeout: SpeechToText::DEFAULT_TIMEOUT)
      @base_url = base_url
      @read_timeout = read_timeout
    end

    def transcribe(audio, content_type:)
      uri = URI.join("#{base_url}/", INFERENCE_PATH)
      request = Net::HTTP::Post.new(uri)
      request["Content-Type"] = content_type
      request["Accept"] = "application/json"
      request.body = audio

      response = Net::HTTP.start(uri.host, uri.port,
                                 read_timeout: read_timeout,
                                 open_timeout: read_timeout,
                                 write_timeout: read_timeout,
                                 use_ssl: uri.scheme == "https") do |http|
        http.request(request)
      end

      SpeechToText::Response.new(response.code.to_i, parse_body(response.body))
    rescue StandardError => e
      SpeechToText::Response.new(502, { "error" => { "message" => "STT unavailable: #{e.message}" } })
    end

    private

    def parse_body(body)
      JSON.parse(body)
    rescue JSON::ParserError
      body
    end
  end
end
