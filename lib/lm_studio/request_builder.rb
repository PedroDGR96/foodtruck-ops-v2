require_relative "base"

module LmStudio
  # Mirrors the daemon's do_POST mutation: substitutes the MVP model name for
  # the engine model, drops any client-supplied system messages, and splices
  # the Bento system block in front. Optional params (max_tokens, temperature)
  # are passed through only when present.
  class RequestBuilder
    def self.build(payload, system_block:, engine_model: ENV.fetch("BENTO_ENGINE_MODEL", LmStudio::DEFAULT_MODEL))
      raw = payload.to_h.transform_keys(&:to_sym)
      model = raw[:model] == "bento-mvp" ? engine_model : raw[:model]
      messages = Array(raw[:messages]).reject { |m| m[:role] == "system" || m["role"] == "system" }

      {
        model: model,
        messages: [ { role: "system", content: system_block } ] + messages,
        max_tokens: raw[:max_tokens],
        temperature: raw[:temperature]
      }.compact
    end
  end
end
