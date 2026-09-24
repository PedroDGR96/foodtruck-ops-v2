module LmStudio
  DEFAULT_URL = "http://host.docker.internal:8000".freeze
  DEFAULT_MODEL = "qwen3.8-27b-uncensored-hauhaucs-aggressive-mtp".freeze
  DEFAULT_TIMEOUT = 900

  class Response < Data.define(:status, :body)
    def success?
      status.between?(200, 299)
    end
  end

  class Error < StandardError; end

  class Base
    def chat(_payload)
      raise NotImplementedError
    end
  end
end
