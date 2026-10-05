require "rails_helper"

# Raised 2026-09-28. She reasons before answering, and reasoning is paid from the
# same allowance as the answer. At DEFAULT_MAX_TOKENS = 1_600 she reached the
# ceiling and shipped answers chopped mid-sentence, because the retry only ever
# looked for EMPTY content.
RSpec.describe BentoPromptJob, type: :job do
  include ActiveJob::TestHelper

  let(:business) { create(:business) }
  let(:user_message) { Tenancy.with_business(business) { create(:bento_message, business: business, role: "user", content: "olá") } }

  around do |example|
    LmStudio::Registry.reset!
    example.run
  ensure
    LmStudio::Registry.reset!
  end

  def tenancy(&block) = Tenancy.with_business(business, &block)

  def reply(content:, finish_reason: "stop")
    LmStudio::Response.new(200, {
      "id" => "x", "model" => LmStudio::DEFAULT_MODEL,
      "choices" => [ { "finish_reason" => finish_reason,
                       "message" => { "role" => "assistant",
                                      "content" => content,
                                      "reasoning_content" => "pensou muito" } } ]
    })
  end

  def job_for(payload = { "max_tokens" => 16_000 })
    described_class.new(user_message.business_id, user_message.id,
                        "chat_mode" => "default", "payload" => payload)
  end

  it "no longer defaults to 1_600, and the clamp no longer clips the default" do
    # CHANGED 2026-10-05: the default is 50_000, raised from 24_000 when 45 messages
    # of history went in. Assert the relationship, not the literal — the literal is
    # what made this go red twice while the code was correct.
    expect(BentoChatController::DEFAULT_MAX_TOKENS).to be > 24_000
    expect(BentoChatController::MAX_MAX_TOKENS).to be >= BentoChatController::DEFAULT_MAX_TOKENS
  end

    it "keeps the retry budget strictly above the default so a retry is never a no-op" do
      # CHANGED 2026-09-30: the default rose to 24_000 and the retry budget was
      # 24_000, which made the retry a literal no-op — the exact "re-ask with a much
      # larger budget" contract this asserts has to protect.
      expect(BentoPromptJob::EMPTY_RETRY_BUDGET).to be > BentoChatController::DEFAULT_MAX_TOKENS
      # CHANGED 2026-10-05: MAX_MAX_TOKENS fell 55_000 -> 50_000 when 45 messages
      # of history went in, and the retry ceiling fell with it. The retry is the
      # INTERNAL escalation, so it is allowed to exceed what a client may ask for
      # — that is the whole point of it. What it must never do is sit below the
      # ask it is rescuing, so this now asserts the real invariant: strictly above
      # the ceiling it has to clear, and at or below what the engine accepts.
      expect(BentoPromptJob::EMPTY_RETRY_BUDGET).to be > BentoChatController::MAX_MAX_TOKENS
      expect(BentoPromptJob::EMPTY_RETRY_BUDGET).to be <= described_class::MAX_RETRY_MAX_TOKENS
    end

    it "gives a truncated-at-the-ceiling reply a retry budget above the ceiling it failed at" do
      # REGRESSION 2026-10-01: EMPTY_RETRY_BUDGET was pinned to exactly
      # MAX_MAX_TOKENS (32_000). The retry takes `max(payload, EMPTY_RETRY_BUDGET)`,
      # so a reply cut at the ceiling was re-asked at the identical budget and cut
      # again — the safety net could never rescue the one case it exists for. The
      # default is what actually reaches the engine, so the retry must clear BOTH
      # the default and the ceiling a caller may already have asked for.
      payload = { "max_tokens" => BentoChatController::MAX_MAX_TOKENS }
      job = job_for(payload)
      allow(job).to receive(:persist_assistant) { |_, _| double(content: "cortada") }

      captured = nil
      allow(job).to receive(:retry_with_more_budget) do |p|
        captured = p
        reply(content: "a resposta inteira")
      end

      tenancy do
        job.send(:process_reply, user_message,
                 reply(content: "cortada a meio", finish_reason: "length"), payload: payload)
      end

      expect(captured).to be_present
      expect(captured["max_tokens"]).to be > BentoChatController::MAX_MAX_TOKENS
    end


  describe "escalate_budget" do
    let(:job) { job_for }

    # REGRESSION 2026-10-01: the budget was read as `payload[:max_tokens]` while
    # the payload carries the STRING key, so `asked_for` was always 0 and the
    # escalation collapsed to EMPTY_RETRY_BUDGET. This is the pin for that read.
    #
    # CHANGED 2026-10-05: the probe value moved 40_000 -> 54_000. At 40_000 the
    # test could no longer fail: `max(40_000 + 5_000, EMPTY_RETRY_BUDGET)` and
    # `max(0 + 5_000, EMPTY_RETRY_BUDGET)` both land on the floor, so a misread
    # key produced an identical result and the assertion held either way. 54_000
    # is the value where a correct read (59_000, clamped to 55_000) and a misread
    # one (50_000) differ, so this fails if the string-key read ever regresses.
    it "reads the string key that JSON round-tripping actually produces" do
      escalated = job.send(:escalate_budget, { "max_tokens" => 54_000 })

      expect(escalated["max_tokens"]).to eq(55_000)
    end

    # ...and it must not answer a string key with a symbol one, or the payload
    # serialises `max_tokens` twice.
    it "never mixes a symbol key into a string-keyed payload" do
      escalated = job.send(:escalate_budget, { "max_tokens" => 54_000 })

      expect(escalated.key?(:max_tokens)).to be(false)
      expect(escalated.keys.count { |k| k.to_s == "max_tokens" }).to eq(1)
    end

    it "follows a symbol-keyed payload too" do
      escalated = job.send(:escalate_budget, { max_tokens: 54_000 })

      expect(escalated[:max_tokens]).to eq(55_000)
      expect(escalated.key?("max_tokens")).to be(false)
    end

    it "never mutates the payload it was given" do
      original = { "max_tokens" => 40_000, "messages" => [] }
      job.send(:escalate_budget, original)

      expect(original["max_tokens"]).to eq(40_000)
    end

    # REGRESSION 2026-10-01: "ceiling + headroom" would be 60_000 on the current
    # ceiling, and the engine's LOADED context is 72_192 with a 14_080-token
    # worst-case prompt (measured 2026-10-05: 546 system + 1_664 recall + 5_942
    # full belief file + 5_868 from 45 history messages + ~60 framing). The retry
    # must stay strictly above the ceiling it failed at AND inside the window.
    #
    # The old assertion was `48_896 - 5_700`. Both numbers were wrong now: the
    # card is 72_192 (262_144 is the model maximum that is not loaded), and the
    # prompt is 14_080 at 45 messages, not ~5_700. The old figure made the
    # assertion unsatisfiable and it went red without describing a real defect.
    it "stays inside the loaded context window while still beating the ceiling" do
      escalated = job.send(:escalate_budget, { "max_tokens" => BentoChatController::MAX_MAX_TOKENS })

      expect(escalated["max_tokens"]).to be > BentoChatController::MAX_MAX_TOKENS
      expect(escalated["max_tokens"]).to be <= described_class::MAX_RETRY_MAX_TOKENS
      # Loaded card less the measured worst-case prompt. Read from the engine
      # itself, and asserted as a relationship so a future context change lands
      # here as a failure to be reconsidered rather than a silently stale bound.
      expect(escalated["max_tokens"]).to be <=
        BentoChatController::CONTEXT_CARD_TOKENS - 14_080
    end

    it "returns nil for a blank payload rather than guessing a budget" do
      expect(job.send(:escalate_budget, nil)).to be_nil
    end

    it "always clears the default budget" do
      escalated = job.send(:escalate_budget, { "max_tokens" => 1_000 })

      expect(escalated["max_tokens"]).to be > BentoChatController::DEFAULT_MAX_TOKENS
    end
  end

  describe "truncation detection" do
    let(:job) { job_for }

    it "treats finish_reason length as truncated" do
      expect(job.send(:truncated_by_budget?, reply(content: "cortad", finish_reason: "length"))).to be(true)
    end

    it "treats a clean stop as not truncated" do
      expect(job.send(:truncated_by_budget?, reply(content: "completo", finish_reason: "stop"))).to be(false)
    end

    it "treats a missing finish_reason as not truncated, so a shape change cannot loop" do
      body = { "choices" => [ { "message" => { "role" => "assistant", "content" => "oi" } } ] }
      expect(job.send(:truncated_by_budget?, LmStudio::Response.new(200, body))).to be(false)
    end

    it "retries once with headroom when the answer was chopped" do
      retried = false
      allow(job).to receive(:retry_with_more_budget) do |payload|
        retried = true
        expect(payload).to be_present
        reply(content: "a resposta inteira")
      end
      allow(job).to receive(:persist_assistant) { |_, _| double(content: "a resposta inteira") }

      tenancy do
        job.send(:process_reply, user_message, reply(content: "cortad no meio", finish_reason: "length"),
                             payload: { "max_tokens" => 16_000 })
      end

      expect(retried).to be(true)
    end

    it "does NOT retry a reply that finished cleanly" do
      expect(job).not_to receive(:retry_with_more_budget)
      allow(job).to receive(:persist_assistant) { |_, _| double(content: "boa") }

      tenancy do
        job.send(:process_reply, user_message, reply(content: "boa", finish_reason: "stop"),
                             payload: { "max_tokens" => 16_000 })
      end
    end

    it "keeps the chopped reply rather than losing it when the retry also truncates" do
      allow(job).to receive(:retry_with_more_budget) { reply(content: "ainda cortada", finish_reason: "length") }
      allow(job).to receive(:persist_assistant) { |_, _| double(content: "cortad no meio") }

      tenancy do
        expect { job.send(:process_reply, user_message, reply(content: "cortad no meio", finish_reason: "length"),
                                               payload: { "max_tokens" => 16_000 }) }.not_to raise_error
      end
    end

    # FIXED 2026-10-05. When the retry ALSO truncated, the old code fell straight
    # through to persist_assistant with the ORIGINAL reply -- silently shipping an
    # answer cut mid-sentence, with nothing anywhere saying a rescue had been
    # attempted and failed. The spec above only asserted "does not raise", which
    # passed through exactly this hole.
    it "prefers the longer retry when the retry also truncates" do
      persisted = nil
      allow(job).to receive(:retry_with_more_budget) { reply(content: "a resposta muito mais longa", finish_reason: "length") }
      allow(job).to receive(:persist_assistant) { |_, r| persisted = job.send(:visible_content, r); double(content: persisted) }

      tenancy do
        job.send(:process_reply, user_message, reply(content: "curta", finish_reason: "length"),
                                 payload: { "max_tokens" => 16_000 })
      end

      expect(persisted).to eq("a resposta muito mais longa")
    end

    it "warns when a still-truncated retry leaves only the shorter original" do
      persisted = nil
      allow(job).to receive(:retry_with_more_budget) { reply(content: "curta tbm", finish_reason: "length") }
      allow(job).to receive(:persist_assistant) { |_, r| persisted = job.send(:visible_content, r); double(content: persisted) }
      allow(Rails.logger).to receive(:warn)

      tenancy do
        job.send(:process_reply, user_message, reply(content: "bem mais longa que a retry", finish_reason: "length"),
                                 payload: { "max_tokens" => 16_000 })
      end

      expect(persisted).to eq("bem mais longa que a retry")
      expect(Rails.logger).to have_received(:warn).with(/truncada mesmo apos retry/)
    end
  end

  # The overflow-shrink path had NO coverage at all before 2026-10-05, which is
  # how it managed to carry two defects for as long as it did.
  describe "context overflow recovery" do
    let(:job) { job_for }

    def overflow_reply
      LmStudio::Response.new(400, {
        "error" => { "code" => 400, "message" => "request (999999 tokens) exceeds the available context size (72192 tokens)",
                     "type" => "exceed_context_size_error" }
      })
    end

    it "shrinks the budget and recovers on the first overflow" do
      asked = []
      allow(job).to receive(:retry_with_more_budget) do |p, **|
        asked << p["max_tokens"]
        reply(content: "agora coube")
      end
      allow(job).to receive(:persist_assistant) { |_, _| double(content: "agora coube") }

      tenancy do
        job.send(:process_reply, user_message, overflow_reply, payload: { "max_tokens" => 60_000 })
      end

      expect(asked).to eq([ 30_000 ])
    end

    # FIXED 2026-10-05: the recursive call dropped `payload:`, so a SECOND overflow
    # had nothing to reduce and fell through to the original 400. The "retry" only
    # ever worked for the first overflow. Termination is by halving: each pass
    # halves, and reduce_budget returns nil at MIN_MAX_TOKENS.
    it "keeps halving across repeated overflows instead of dying on the second" do
      asked = []
      allow(job).to receive(:retry_with_more_budget) do |p, **|
        asked << p["max_tokens"]
        overflow_reply
      end
      allow(job).to receive(:fail_non_retryable) { |_, _| :failed }

      tenancy do
        job.send(:process_reply, user_message, overflow_reply, payload: { "max_tokens" => 40_000 })
      end

      expect(asked).to eq([ 20_000, 10_000, 8_192 ])
      expect(asked.uniq.length).to be > 1
    end

    it "logs the overflow cause rather than blaming missing content" do
      allow(job).to receive(:retry_with_more_budget) { reply(content: "coube") }
      allow(job).to receive(:persist_assistant) { |_, _| double(content: "coube") }
      allow(Rails.logger).to receive(:info)

      tenancy do
        job.send(:process_reply, user_message, overflow_reply, payload: { "max_tokens" => 60_000 })
      end

      expect(Rails.logger).to have_received(:info).with(/contexto excedido/)
      expect(Rails.logger).not_to have_received(:info).with(/sem conteúdo visível/)
    end
  end
end
