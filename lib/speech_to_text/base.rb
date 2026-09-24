require "json"
require "net/http"
require "uri"

module SpeechToText
  DEFAULT_URL = "http://host.docker.internal:8091".freeze
  DEFAULT_TIMEOUT = 120
  Response = Data.define(:status, :body) do
    def success?
      status.between?(200, 299)
    end
  end

  class Error < StandardError; end

  class Base
    def transcribe(_audio, content_type:)
      raise NotImplementedError
    end
  end
end
