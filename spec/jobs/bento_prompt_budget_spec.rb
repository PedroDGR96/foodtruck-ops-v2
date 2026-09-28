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
    expect(BentoChatController::DEFAULT_MAX_TOKENS).to eq(16_000)
    expect(BentoChatController::MAX_MAX_TOKENS).to be >= BentoChatController::DEFAULT_MAX_TOKENS
  end

  it "keeps the retry budget above the default so a retry is never a no-op" do
    expect(BentoPromptJob::EMPTY_RETRY_BUDGET).to be > BentoChatController::DEFAULT_MAX_TOKENS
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
