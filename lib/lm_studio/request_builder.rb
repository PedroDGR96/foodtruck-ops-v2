require_relative "base"

module LmStudio
  # Mirrors the daemon's do_POST mutation: substitutes the MVP model name for
  # the engine model, drops any client-supplied system messages, and splices
  # the Bento system block in front. Optional params (max_tokens, temperature)
  # are passed through only when present.
  #
  # `trailing_system` is a volatile block (the clock/status line) that used to
  # live at the end of the system block. That put ~12k tokens of unchanged text
  # — system block, recall, self-notes, and the whole message history — AFTER
  # the only part of the prompt that changes every turn. llama.cpp prompt
  # caching reuses the longest identical *prefix*, so the cache broke at the
  # clock and the history was re-prefilled on every single message.
  #
  # Injecting it just before the final message instead makes
  # [system block + history] a reusable prefix, leaving only the clock and the
  # new message to prefill. The model still sees the status; it just sees it
  # after the conversation rather than before it.
  class RequestBuilder
    def self.build(payload, system_block:, trailing_system: nil,
                   engine_model: ENV.fetch("BENTO_ENGINE_MODEL", LmStudio::DEFAULT_MODEL))
      raw = payload.to_h.transform_keys(&:to_sym)
      model = raw[:model] == "bento-mvp" ? engine_model : raw[:model]
      messages = Array(raw[:messages]).reject { |m| m[:role] == "system" || m["role"] == "system" }

      assembled = [ { role: "system", content: system_block } ] + messages
      # Sit immediately before the final message: everything above is a
      # cacheable prefix, and only this plus the new message is fresh.
      #
      # NOTE: Array#insert(-1, x) APPENDS in Ruby, it does not insert before the
      # last element. Sliced explicitly so the intent is unambiguous — this was a
      # real off-by-one that the ordering specs caught.
      if trailing_system.present?
        assembled = assembled[0...-1] + [ { role: "system", content: trailing_system } ] + assembled[-1..]
      end

      {
        model: model,
        messages: assembled,
        max_tokens: raw[:max_tokens],
        temperature: raw[:temperature]
      }.compact
    end
  end
end
