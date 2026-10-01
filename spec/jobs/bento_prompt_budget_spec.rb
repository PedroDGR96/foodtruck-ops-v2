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
    expect(BentoChatController::DEFAULT_MAX_TOKENS).to eq(24_000)
    expect(BentoChatController::MAX_MAX_TOKENS).to be >= BentoChatController::DEFAULT_MAX_TOKENS
  end

    it "keeps the retry budget strictly above the default so a retry is never a no-op" do
      # CHANGED 2026-09-30: the default rose to 24_000 and the retry budget was
      # 24_000, which made the retry a literal no-op — the exact "re-ask with a much
      # larger budget" contract this asserts has to protect.
      expect(BentoPromptJob::EMPTY_RETRY_BUDGET).to be > BentoChatController::DEFAULT_MAX_TOKENS
      expect(BentoPromptJob::EMPTY_RETRY_BUDGET).to be <= BentoChatController::MAX_MAX_TOKENS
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
    it "reads the string key that JSON round-tripping actually produces" do
      escalated = job.send(:escalate_budget, { "max_tokens" => 40_000 })

      expect(escalated["max_tokens"]).to be > BentoChatController::MAX_MAX_TOKENS
    end

    # ...and it must not answer a string key with a symbol one, or the payload
    # serialises `max_tokens` twice.
    it "never mixes a symbol key into a string-keyed payload" do
      escalated = job.send(:escalate_budget, { "max_tokens" => 40_000 })

      expect(escalated.key?(:max_tokens)).to be(false)
      expect(escalated.keys.count { |k| k.to_s == "max_tokens" }).to eq(1)
    end

    it "follows a symbol-keyed payload too" do
      escalated = job.send(:escalate_budget, { max_tokens: 40_000 })

      expect(escalated[:max_tokens]).to be > BentoChatController::MAX_MAX_TOKENS
      expect(escalated.key?("max_tokens")).to be(false)
    end

    it "never mutates the payload it was given" do
      original = { "max_tokens" => 40_000, "messages" => [] }
      job.send(:escalate_budget, original)

      expect(original["max_tokens"]).to eq(40_000)
    end

    # REGRESSION 2026-10-01: "ceiling + headroom" is 44_000, and the 27B has a
    # 48_896-token context with a ~5_700-token prompt -- 44_000 would overflow the
    # window and turn a truncated reply into a hard error. The retry must stay
    # strictly above the ceiling it failed at AND inside the window.
    it "stays inside the context window while still beating the ceiling" do
      escalated = job.send(:escalate_budget, { "max_tokens" => BentoChatController::MAX_MAX_TOKENS })

      expect(escalated["max_tokens"]).to be > BentoChatController::MAX_MAX_TOKENS
      expect(escalated["max_tokens"]).to be <= described_class::MAX_RETRY_MAX_TOKENS
      # 48_896 context - ~5_700 prompt measured on the real system.
      expect(escalated["max_tokens"]).to be <= 48_896 - 5_700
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
  end
end
