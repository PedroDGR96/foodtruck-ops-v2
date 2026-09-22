require_relative "base"

module LmStudio
  # Deterministic stand-in for the real HTTP client. Records the last payload it
  # was handed so specs can assert the request shape without a network.
  class MockClient < Base
    attr_reader :last_payload

    def initialize(reply: nil)
      @reply = reply || default_reply
      @last_payload = nil
    end

    def chat(payload)
      @last_payload = payload
      LmStudio::Response.new(200, @reply)
    end

    private

    def default_reply
      {
        "id" => "mock-chatcmpl-1",
        "object" => "chat.completion",
        "model" => LmStudio::DEFAULT_MODEL,
        "choices" => [
          {
            "index" => 0,
            "message" => {
              "role" => "assistant",
              "content" => "Olá, Pedro! 🌗 Estou de vigia.",
              "reasoning_content" => "Retomei a âncora; estou em casa."
            },
            "finish_reason" => "stop"
          }
        ]
      }
    end
  end
end
