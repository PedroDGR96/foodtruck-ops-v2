require "rails_helper"

# Pure unit spec: no tenant rows, no tenancy block — BentoPromptCapacity never
# touches the database, and keeping it that way is part of the contract (a
# pre-request guard must not need RLS context to answer).
RSpec.describe BentoPromptCapacity do
  def payload_for(messages, max_tokens: 50_000, key: "max_tokens")
    { "model" => "bento-mvp", "messages" => messages, key => max_tokens }
  end

  describe ".estimate_text_tokens" do
    it "counts 350 chars as 100 tokens at 3.5 chars per token" do
      expect(described_class.estimate_text_tokens("a" * 350)).to eq(100)
    end

    it "rounds up a fractional estimate rather than hiding a token" do
      expect(described_class.estimate_text_tokens("a" * 351)).to eq(101)
    end

    it "counts characters, not bytes, so accented prose is not inflated" do
      # "é" is 1 char but 2 bytes: chars-based says 100, bytes-based would say ~200.
      expect(described_class.estimate_text_tokens("é" * 350)).to eq(100)
    end

    it "counts nothing as nothing" do
      expect(described_class.estimate_text_tokens("")).to eq(0)
      expect(described_class.estimate_text_tokens(nil)).to eq(0)
    end
  end

  describe ".prompt_tokens" do
    it "sums text plus per-message framing" do
      messages = [ { "role" => "system", "content" => "a" * 350 },
                   { role: "user", content: "b" * 350 } ]

      expect(described_class.prompt_tokens({ messages: messages }))
        .to eq(100 + 100 + 2 * described_class::PER_MESSAGE_OVERHEAD_TOKENS)
    end

    it "reads string-keyed messages from a JSON round-tripped payload" do
      messages = [ { "role" => "user", "content" => "a" * 35 } ]

      expect(described_class.prompt_tokens({ "messages" => messages })).to eq(10 + 4)
    end

    it "counts a bare string message instead of raising" do
      expect(described_class.prompt_tokens({ messages: [ "olá" ] }))
        .to eq(described_class.estimate_text_tokens("olá") + 4)
    end

    it "treats nil content as framing only" do
      expect(described_class.prompt_tokens({ messages: [ { role: "user", content: nil } ] })).to eq(4)
    end

    it "stringifies non-string content instead of raising" do
      expect(described_class.prompt_tokens({ messages: [ { role: "user", content: 12345 } ] }))
        .to eq(described_class.estimate_text_tokens("12345") + 4)
    end

    it "counts image-turn arrays by their text parts plus the image allowance, never the base64" do
      blob = "iVBORw0KGgo" * 10_000 # ~110KB of base64 must not become ~30k tokens
      content = [ { type: "text", text: "a" * 35 },
                  { type: "image_url", image_url: { url: "data:image/png;base64,#{blob}" } } ]

      expect(described_class.prompt_tokens({ messages: [ { role: "user", content: content } ] }))
        .to eq(10 + described_class::IMAGE_TOKEN_ALLOWANCE + 4)
    end

    it "reads string-keyed multimodal parts too" do
      content = [ { "type" => "text", "text" => "a" * 35 } ]

      expect(described_class.prompt_tokens({ "messages" => [ { "role" => "user", "content" => content } ] }))
        .to eq(10 + 4)
    end

    it "counts a non-hash part by its string form" do
      expect(described_class.prompt_tokens({ messages: [ { role: "user", content: [ 42 ] } ] }))
        .to eq(described_class.estimate_text_tokens("42") + 4)
    end

    it "counts a missing message list as zero" do
      expect(described_class.prompt_tokens({})).to eq(0)
      expect(described_class.prompt_tokens(nil)).to eq(0)
    end
  end

  describe ".resolve_max_tokens" do
    it "reads the string key a JSON round-trip produces" do
      expect(described_class.resolve_max_tokens({ "max_tokens" => 30_000 })).to eq(30_000)
    end

    it "reads the symbol key a freshly built payload carries" do
      expect(described_class.resolve_max_tokens({ max_tokens: 30_000 })).to eq(30_000)
    end

    it "parses a numeric string" do
      expect(described_class.resolve_max_tokens({ "max_tokens" => "30000" })).to eq(30_000)
    end

    it "falls back when the budget is missing, blank, or unusable" do
      fallback = described_class::FALLBACK_COMPLETION_TOKENS

      expect(described_class.resolve_max_tokens({})).to eq(fallback)
      expect(described_class.resolve_max_tokens(nil)).to eq(fallback)
      expect(described_class.resolve_max_tokens({ "max_tokens" => "banana" })).to eq(fallback)
      expect(described_class.resolve_max_tokens({ "max_tokens" => -5 })).to eq(fallback)
      expect(described_class.resolve_max_tokens({ "max_tokens" => 0 })).to eq(fallback)
    end
  end

  describe ".ceiling_for" do
    it "is card minus completion minus margin" do
      expect(described_class.ceiling_for(50_000)).to eq(72_192 - 50_000 - 3_000)
    end

    it "grows when the completion budget shrinks" do
      expect(described_class.ceiling_for(8_192)).to be > described_class.ceiling_for(50_000)
    end

    it "accepts an explicit card and margin for retuning without touching constants" do
      expect(described_class.ceiling_for(10_000, card_tokens: 40_000, margin_tokens: 1_000)).to eq(29_000)
    end
  end

  describe ".check" do
    it "passes a normal-size prompt" do
      result = described_class.check(payload_for([ { "role" => "user", "content" => "olá, bento" } ]))

      expect(result).to be_ok
      expect(result.overflow?).to be(false)
      expect(result.message).to be_nil
      expect(result.max_tokens).to eq(50_000)
      expect(result.ceiling_tokens).to eq(72_192 - 50_000 - 3_000)
    end

    it "refuses a prompt that alone exceeds card minus max_tokens, in Portuguese" do
      giant = payload_for([ { "role" => "system", "content" => "s" * 70_000 } ])

      result = described_class.check(giant)

      expect(result.overflow?).to be(true)
      expect(result).not_to be_ok
      expect(result.prompt_tokens).to be > result.ceiling_tokens
      expect(result.message).to match(/grande demais para o contexto/)
      expect(result.message).to include("max_tokens=50000")
    end

    it "lets the same large prompt through when the completion budget — and only it — shrinks" do
      # ~19_500 prompt tokens: over the 19_192 ceiling at max 50k, under the
      # 60_... ceiling at max 8k. Only the budget moved, nothing was re-estimated.
      content = "p" * 68_000
      tight = payload_for([ { "role" => "user", "content" => content } ], max_tokens: 50_000)
      roomy = payload_for([ { "role" => "user", "content" => content } ], max_tokens: 8_192)

      expect(described_class.check(tight).overflow?).to be(true)
      expect(described_class.check(roomy)).to be_ok
    end
  end

  describe ".check!" do
    it "returns the result when the prompt fits" do
      payload = payload_for([ { "role" => "user", "content" => "cabe" } ])

      result = described_class.check!(payload)

      expect(result).to be_ok
      expect(result.prompt_tokens).to be <= result.ceiling_tokens
    end

    it "raises PromptTooLarge with the refusal text when it does not" do
      giant = payload_for([ { "role" => "system", "content" => "s" * 70_000 } ])

      expect { described_class.check!(giant) }
        .to raise_error(BentoPromptCapacity::PromptTooLarge, /grande demais para o contexto/)
    end

    it "honours explicit card and margin overrides" do
      payload = payload_for([ { "role" => "user", "content" => "a" * 3_500 } ])

      expect(described_class.check(payload, card_tokens: 200_000, margin_tokens: 0)).to be_ok
      expect { described_class.check!(payload, card_tokens: 5_000, margin_tokens: 0) }
        .to raise_error(BentoPromptCapacity::PromptTooLarge)
    end
  end

  describe "BentoPromptJob wiring" do
    let(:business) { create(:business) }

    def tenancy(&block) = Tenancy.with_business(business, &block)

    around do |example|
      LmStudio::Registry.reset!
      example.run
    ensure
      LmStudio::Registry.reset!
    end

    def user_row!
      tenancy do
        BentoMessage.create!(business: business, role: "user", content: "oi",
                             generation_status: BentoMessage::GENERATION_QUEUED)
      end
    end

    def run_job(row, payload)
      BentoPromptJob.perform_now(business.id, row.id, "chat_mode" => "smart", "payload" => payload)
    end

    it "never calls the engine and fails the row with the refusal when the prompt exceeds the ceiling" do
      mock = LmStudio::MockClient.new
      LmStudio::Registry.register(:lm_studio, mock)
      row = user_row!
      giant = { "model" => "bento-mvp",
                "messages" => [ { "role" => "system", "content" => "s" * 70_000 } ],
                "max_tokens" => 50_000 }

      expect { run_job(row, giant) }.not_to raise_error

      expect(mock.payloads).to be_empty
      tenancy do
        row.reload
        expect(row.generation_status).to eq(BentoMessage::GENERATION_FAILED)
        expect(row.generation_error).to match(/grande demais para o contexto/)
        expect(BentoMessage.where(role: "assistant").count).to eq(0)
      end
    end

    it "lets a fitting prompt through to the engine" do
      mock = LmStudio::MockClient.new
      LmStudio::Registry.register(:lm_studio, mock)
      row = user_row!
      small = { "model" => "bento-mvp",
                "messages" => [ { "role" => "user", "content" => "oi" } ],
                "max_tokens" => 50_000 }

      expect { run_job(row, small) }.not_to raise_error

      expect(mock.payloads.size).to eq(1)
      tenancy do
        expect(row.reload.generation_status).to eq(BentoMessage::GENERATION_SUCCEEDED)
      end
    end
  end
end
