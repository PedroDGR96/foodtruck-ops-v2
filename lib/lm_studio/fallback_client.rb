require_relative "base"
require_relative "client"

module LmStudio
  # Resilience wrapper mirroring the road daemon (bento-road-3087.py): a 429 or
  # 502 from the primary server is retried against a chain of spare LM Studio
  # servers, once each, in order. Image payloads may use only spares explicitly
  # marked vision-capable; text-only custom spares never receive images.
  #
  # Spares come from BENTO_FALLBACK_MODELS, e.g.
  #   "qwen3.8-9b-heretic-uncensored-nvfp4@http://192.168.0.85:8000,qwen3.8-9b-distill-uncensored-heretic"
  # (a bare model name targets LM_STUDIO_URL). With the env empty the wrapper
  # behaves exactly like the plain client.
  class FallbackClient < Base
    # 429 and 502 mirror the road daemon's retry set. 503 is the "no free
    # prediction slot" answer a single-slot LM Studio box gives when another
    # generation is already running — treating it as terminal would throw away
    # the whole attempt (and the next spare) on a box that heals in seconds.
    RETRYABLE_STATUSES = [ 429, 502, 503 ].freeze
    VISION_FALLBACK_MODELS = [
      "qwen3.8-9b-heretic-uncensored-nvfp4",
      "qwen3.8-9b-distill-uncensored-heretic"
    ].freeze
    # NOTE: order already puts the reachable spare first — 192.168.0.245 measured
    # 2.5ms on /v1/models while 192.168.0.85 returns HTTP 000. An earlier note here
    # claimed .85 was tried first and cost a 900s timeout; that was wrong, and the
    # order was never the bug. The dead .85 is genuinely unreachable, which is its
    # own problem, and it is still last so it only costs time once .245 is spent.
    DEFAULT_FALLBACK_MODELS = [
      "qwen3.8-9b-distill-uncensored-heretic@http://192.168.0.245:1234",
      "qwen3.8-9b-heretic-uncensored-nvfp4@http://192.168.0.85:1234"
    ].join(",").freeze

    attr_reader :spares

    def initialize(primary:, spares: [])
      @primary = primary
      @spares = spares
    end

    # Real adapters wired from the environment.
    def self.from_env(env = ENV.fetch("BENTO_FALLBACK_MODELS", DEFAULT_FALLBACK_MODELS))
      spares = parse_specs(env).map do |spec|
        {
          model: spec[:model],
          client: Client.new(base_url: spec[:url]),
          vision: VISION_FALLBACK_MODELS.include?(spec[:model])
        }
      end
      new(primary: Client.new, spares: spares)
    end

    def chat(payload)
      return chat_spares(payload) if fast_mode? && eligible_spares(payload).any?
      return @primary.chat(payload) if fast_mode?

      reply = @primary.chat(payload)
      return reply unless retryable_status?(reply.status)

      chat_spares(payload, reply)
    end

    def chat_spares(payload, final_reply = nil)
      reply = final_reply
      eligible_spares(payload).each do |spare|
        retry_payload = payload.to_h.transform_keys(&:to_s).merge("model" => spare[:model])
        reply = spare[:client].chat(retry_payload)
        return reply unless retryable_status?(reply.status)
      end
      reply
    end

    def fast_mode?
      defined?(Current) && Current.chat_mode.to_s.strip.downcase == "fast"
    end

    # VLM guard: true when any message content carries an image_url part.
    def self.payload_has_image?(payload)
      messages = [ payload.to_h[:messages], payload.to_h["messages"] ].compact.first || []
      Array(messages).any? do |message|
        content = message.is_a?(Hash) ? (message[:content] || message["content"]) : nil
        next false unless content.is_a?(Array)

        content.any? { |part| part.is_a?(Hash) && [ part[:type], part["type"] ].include?("image_url") }
      end
    end

    def self.parse_specs(env)
      env.to_s.split(",").filter_map do |token|
        token = token.strip
        next if token.empty?

        if (at = token.index("@"))
          { model: token[0...at], url: token[(at + 1)..] }
        else
          { model: token, url: LmStudio::DEFAULT_URL }
        end
      end
    end

    def payload_has_image?(payload)
      self.class.payload_has_image?(payload)
    end

    def eligible_spares(payload)
      return @spares unless payload_has_image?(payload)

      @spares.select { |spare| spare[:vision] }
    end

    def retryable_status?(status)
      RETRYABLE_STATUSES.include?(status)
    end
  end
end
