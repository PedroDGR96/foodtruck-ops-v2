# frozen_string_literal: true

# Pre-request prompt-size guard for Bento turns (the "F-prime" overflow).
#
# The budget bracket in BentoPromptJob only reacts AFTER a request: it shrinks
# max_tokens when the engine 400s, and grows it when the answer truncates. That
# cannot save a turn whose PROMPT itself (system block + history + recall +
# notice + status line + user text) already exceeds (card − max_tokens),
# because no max_tokens reduction makes room that is not there — LM Studio
# either truncates the middle silently or 400s, and the retry just halves into
# the same wall.
#
# So this guard measures the assembled prompt BEFORE any request goes out and
# refuses loudly instead of sending a doomed one. It is deliberately a pure,
# dependency-free service:
#
#   - it READS budgets (max_tokens comes from the payload itself) but never
#     WRITES them — no constant here moves EMPTY_RETRY_BUDGET, MIN/MAX/DEFAULT
#     or the overflow/shrink logic owned by the shrink-bracket branch;
#   - its card figure is a frozen local snapshot, NOT a reference to
#     BentoChatController::CONTEXT_CARD_TOKENS, so a card edit in another branch
#     can never silently move this ceiling (if the loaded context changes, this
#     constant must be reconsidered on purpose — see LOADED_CARD_TOKENS).
#
# Wired at the top of BentoPromptJob#run, before the first adapter.chat: the
# built payload is checked and the row fails fast with the refusal text when
# the prompt alone exceeds the ceiling. An optional second hook belongs in
# BentoChatController#create right after RequestBuilder.build (422 before
# enqueue) — left out because the job guard already covers every enqueued
# turn and one refusal path beats two.
class BentoPromptCapacity
  # Snapshot of the engine's LOADED context (LM Studio
  # "loaded_context_length": 72192), NOT the advertised model maximum
  # (262144), which is not what is running. Frozen copy on purpose — see the
  # class comment. Re-check against GET /api/v0/models if the engine is
  # reloaded with a different context.
  LOADED_CARD_TOKENS = 72_192

  # Headroom kept between (prompt + max_tokens) and the card. Mirrors the ~3k
  # margin the retry ceiling already leaves at worst case
  # (55_000 + 14_080 = 69_080 against 72_192), and covers estimator slop so a
  # borderline pass cannot become a silent mid-prompt truncation.
  SAFETY_MARGIN_TOKENS = 3_000

  # Assumed completion budget when the payload carries no usable max_tokens.
  # Equals the current controller default, kept as a local copy so a default
  # change cannot silently widen this guard; it is the strict (large)
  # assumption, i.e. the smallest ceiling.
  FALLBACK_COMPLETION_TOKENS = 50_000

  # Token estimate basis. There is no shared tokenizer in this codebase — the
  # two measured figures are BentoSelfNotes' ~3.47 characters per token (prose)
  # and the controller worst-case 24_000 belief bytes ≈ 5_942 tokens (~4.04
  # bytes/token). Chars (String#length), not bytes, is the basis because
  # Portuguese accents are 2 bytes per character and tokenizers count text, not
  # UTF-8 bytes; 3.5 rounds the prose figure in the safe (overestimating)
  # direction.
  CHARS_PER_TOKEN = 3.5

  # Per-message framing (role tags / ChatML separators). The measured framing
  # across a full 47-message prompt is ~60 tokens; 4 per message errs safe and
  # is noise next to a ~19k ceiling.
  PER_MESSAGE_OVERHEAD_TOKENS = 4

  # Fixed allowance per attached image. The base64 payload is NOT token-counted
  # (it is not text the model reads); this allowance stands in for the vision
  # tokens the engine charges instead. Re-measure if the vision cap changes.
  IMAGE_TOKEN_ALLOWANCE = 1_500

  class PromptTooLarge < StandardError; end

  Result = Struct.new(:ok, :prompt_tokens, :max_tokens, :ceiling_tokens, :message, keyword_init: true) do
    def ok? = !!ok
    def overflow? = !ok?
  end

  class << self
    def estimate_text_tokens(text)
      length = text.to_s.length
      return 0 if length.zero?

      (length / CHARS_PER_TOKEN).ceil
    end

    # Token estimate for the whole assembled prompt (the messages array of a
    # built payload, i.e. after LmStudio::RequestBuilder.build). Accepts the
    # string-keyed (post-JSON) and symbol-keyed (freshly built) shapes.
    def prompt_tokens(payload)
      messages = payload_messages(payload)
      return 0 if messages.empty?

      messages.sum { |message| message_tokens(message) }
    end

    # The completion budget this prompt must share the card with. Follows the
    # payload's own key form (string after a JSON round-trip, symbol when
    # freshly built); unusable values fall back to FALLBACK_COMPLETION_TOKENS.
    def resolve_max_tokens(payload)
      hash = payload.to_h
      key = hash.key?("max_tokens") ? "max_tokens" : :max_tokens
      value = Integer(hash[key].to_s.strip, exception: false)
      (value && value.positive?) ? value : FALLBACK_COMPLETION_TOKENS
    end

    # Largest prompt that still leaves room for max_tokens completion tokens
    # inside the card, minus the safety margin.
    def ceiling_for(max_tokens, card_tokens: LOADED_CARD_TOKENS, margin_tokens: SAFETY_MARGIN_TOKENS)
      card_tokens - max_tokens.to_i - margin_tokens.to_i
    end

    def check(payload, card_tokens: LOADED_CARD_TOKENS, margin_tokens: SAFETY_MARGIN_TOKENS)
      max_tokens = resolve_max_tokens(payload)
      used = prompt_tokens(payload)
      ceiling = ceiling_for(max_tokens, card_tokens: card_tokens, margin_tokens: margin_tokens)
      if used <= ceiling
        Result.new(ok: true, prompt_tokens: used, max_tokens: max_tokens, ceiling_tokens: ceiling, message: nil)
      else
        Result.new(ok: false, prompt_tokens: used, max_tokens: max_tokens, ceiling_tokens: ceiling,
                   message: refusal_text(used, max_tokens, ceiling))
      end
    end

    def check!(payload, card_tokens: LOADED_CARD_TOKENS, margin_tokens: SAFETY_MARGIN_TOKENS)
      result = check(payload, card_tokens: card_tokens, margin_tokens: margin_tokens)
      raise PromptTooLarge, result.message unless result.ok?

      result
    end

    private

    def payload_messages(payload)
      hash = payload.to_h
      Array(hash[:messages] || hash["messages"])
    end

    def message_tokens(message)
      content = message.is_a?(Hash) ? (message[:content] || message["content"]) : message.to_s
      PER_MESSAGE_OVERHEAD_TOKENS + content_tokens(content)
    end

    def content_tokens(content)
      case content
      when String then estimate_text_tokens(content)
      when Array then content.sum { |part| part_tokens(part) }
      when nil then 0
      else estimate_text_tokens(content.to_s)
      end
    end

    # Array content is the multimodal (image) shape from engine_input: text
    # parts count normally, image_url parts cost the fixed allowance, and the
    # base64 blob itself is never counted.
    def part_tokens(part)
      return estimate_text_tokens(part.to_s) unless part.is_a?(Hash)

      type = part[:type] || part["type"]
      return IMAGE_TOKEN_ALLOWANCE if type.to_s == "image_url"

      estimate_text_tokens((part[:text] || part["text"]).to_s)
    end

    def refusal_text(used, max_tokens, ceiling)
      "prompt grande demais para o contexto do modelo " \
        "(~#{used} tokens de prompt, teto #{ceiling} para max_tokens=#{max_tokens}) — " \
        "encurta a mensagem, pede um resumo do histórico ou reduz max_tokens"
    end
  end
end
