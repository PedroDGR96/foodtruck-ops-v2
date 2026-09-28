require_relative "base"

module LmStudio
  # Mirrors the daemon's do_POST mutation: substitutes the MVP model name for
  # the engine model, drops any client-supplied system messages, and splices
  # the Bento system block in front. Optional params (max_tokens, temperature)
  # are passed through only when present.
  #
  # `trailing_system` is the volatile block (the clock/status line). It used to
  # be the last layer INSIDE the system block, which put ~12k tokens of unchanged
  # text — system block, recall, self-notes, and the whole message history —
  # AFTER the only part of the prompt that changes every turn. llama.cpp prompt
  # caching reuses the longest identical *prefix*, so the cache broke at the clock
  # and the history was re-prefilled on every single message.
  #
  # It is now appended to the END of the final user message instead.
  #
  # WHY IT GOES IN THE USER MESSAGE AND NOT A SECOND SYSTEM MESSAGE:
  # an earlier attempt inserted it as a second `system` role message and took
  # Bento down for a minute. The engine's chat template raises
  # `System message must be at the beginning` — system messages are only legal
  # first and only once. Appending to the user message is template-legal AND
  # keeps the cacheable prefix: consecutive turns share
  # [system block + history + user text], and only the status (~30 tokens) falls
  # outside it.
  #
  # Measured on her real payload: 53.1s with the clock mid-block against 5.5s
  # with it trailing, 0 against 6,058 cached tokens.
  class RequestBuilder
    SEPARATOR = "\n\n"

    def self.build(payload, system_block:, trailing_system: nil,
                   engine_model: ENV.fetch("BENTO_ENGINE_MODEL", LmStudio::DEFAULT_MODEL))
      raw = payload.to_h.transform_keys(&:to_sym)
      model = raw[:model] == "bento-mvp" ? engine_model : raw[:model]
      messages = Array(raw[:messages]).reject { |m| m[:role] == "system" || m["role"] == "system" }
      messages = append_trailing(messages, trailing_system) if trailing_system.present?

      {
        model: model,
        messages: [ { role: "system", content: system_block } ] + messages,
        max_tokens: raw[:max_tokens],
        temperature: raw[:temperature]
      }.compact
    end

    # Appends the volatile block to the last message's content. `content` is a
    # plain String for text-only turns and an Array of parts when an image is
    # attached, so both shapes have to be handled — engine_input builds the array
    # form, and getting this wrong would silently drop the status on image turns.
    def self.append_trailing(messages, trailing)
      return messages if messages.empty?

      last = messages[-1]
      key = last.key?("content") ? "content" : :content
      updated = last.merge(key => append_to_content(last[key], trailing))
      messages[0...-1] + [ updated ]
    end
    private_class_method :append_trailing

    def self.append_to_content(content, trailing)
      case content
      when String
        content + SEPARATOR + trailing
      when Array
        # Image turn: keep the parts, but make the status land last so it is read
        # after the picture rather than buried in the text part.
        content + [ { type: "text", text: SEPARATOR + trailing } ]
      when nil
        trailing
      else
        content.to_s + SEPARATOR + trailing
      end
    end
    private_class_method :append_to_content
  end
end
