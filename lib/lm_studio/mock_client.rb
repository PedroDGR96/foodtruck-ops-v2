require_relative "base"

module LmStudio
  # Deterministic stand-in for the real HTTP client. Records the payloads it
  # was handed so specs can assert the request shape without a network. Pass
  # `replies:` to replay a sequence of bodies (e.g. a tool-call round followed
  # by the final answer); each entry may be a body hash or a Response.
  class MockClient < Base
    attr_reader :last_payload, :payloads

    def initialize(reply: nil, status: 200, replies: nil)
      @status = status
      @payloads = []
      @last_payload = nil
      @queue = Array(replies).map { |item| body_of(item) }
      @reply = body_of(reply || default_reply)
    end

    def chat(payload)
      @payloads << payload
      @last_payload = payload
      LmStudio::Response.new(@status, @queue.empty? ? @reply : @queue.shift)
    end

    private

    def body_of(item)
      item.is_a?(LmStudio::Response) ? item.body : item
    end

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
