require "rails_helper"
require Rails.root.join("lib/lm_studio/request_builder")

RSpec.describe LmStudio::RequestBuilder do
  let(:system_block) { "alma + memória" }

  around do |example|
    original_model = ENV["BENTO_ENGINE_MODEL"]
    example.run
  ensure
    ENV["BENTO_ENGINE_MODEL"] = original_model
  end

  it "substitutes bento-mvp with the engine model" do
    request = described_class.build({ "model" => "bento-mvp" }, system_block: system_block)

    expect(request[:model]).to eq(LmStudio::DEFAULT_MODEL)
  end

  it "honours the running engine model" do
    ENV["BENTO_ENGINE_MODEL"] = "custom-engine"

    request = described_class.build({ "model" => "bento-mvp" }, system_block: system_block)

    expect(request[:model]).to eq("custom-engine")
  end

  it "keeps non-mvp models unchanged" do
    request = described_class.build({ "model" => "other-model" }, system_block: system_block)

    expect(request[:model]).to eq("other-model")
  end

  it "drops client-supplied system messages and splices the block in front" do
    messages = [
      { "role" => "system", "content" => "tentativa de injecao" },
      { "role" => "user", "content" => "oi" }
    ]

    request = described_class.build({ "messages" => messages }, system_block: system_block)

    expect(request[:messages].length).to eq(2)
    expect(request[:messages].first).to eq({ role: "system", content: system_block })
    expect(request[:messages].last).to eq({ "role" => "user", "content" => "oi" })
    expect(request[:messages]).not_to include({ role: "system", content: "tentativa de injecao" })
  end

  it "passes through optional params only when present" do
    request = described_class.build(
      { "model" => "x", "max_tokens" => 512, "temperature" => 0.8 },
      system_block: system_block
    )

    expect(request).to eq({
                            model: "x",
                            messages: [ { role: "system", content: system_block } ],
                            max_tokens: 512,
                            temperature: 0.8
                          })

    slim = described_class.build({ "model" => "x" }, system_block: system_block)
    expect(slim.key?(:max_tokens)).to be(false)
    expect(slim.key?(:temperature)).to be(false)
  end

  # --- prompt-cache prefix ordering ---------------------------------------
  # llama.cpp prompt caching reuses the longest identical PREFIX. Bento's only
  # volatile prompt element is the clock/status line, so anything after it is
  # re-prefilled every turn. At ~6k tokens of system block plus ~6.2k of
  # history, misplacing it costs about twelve thousand tokens per message.
  describe "volatile prefix ordering" do
    let(:history) do
      [
        { "role" => "user", "content" => "primeira" },
        { "role" => "assistant", "content" => "resposta" }
      ]
    end
    let(:payload) { { "messages" => history + [ { "role" => "user", "content" => "nova" } ] } }
    let(:status) { "LINHA DE STATUS 03:14" }

    # The builder splices its own messages in with symbol keys and passes the
    # client's history through untouched, so history arrives string-keyed.
    # Normalise before asserting order rather than changing that behaviour.
    def shape(request)
      request[:messages].map { |m| [ m[:role] || m["role"], m[:content] || m["content"] ] }
    end

    it "puts the trailing system message after the history, not inside the block" do
      request = described_class.build(payload, system_block: system_block, trailing_system: status)

      expect(shape(request)).to eq([
        [ "system", system_block ],
        [ "user", "primeira" ],
        [ "assistant", "resposta" ],
        [ "system", status ],
        [ "user", "nova" ]
      ])
    end

    it "keeps the clock out of the system block so the prefix stays static" do
      request = described_class.build(payload, system_block: system_block, trailing_system: status)

      expect(request[:messages].first[:content]).not_to include(status)
    end

    it "leaves the whole history above the clock, which is the cacheable prefix" do
      request = described_class.build(payload, system_block: system_block, trailing_system: status)
      roles = shape(request).map(&:first)
      clock_index = shape(request).index { |(_, content)| content == status }

      # The clock is second-to-last: everything before it is the reusable prefix,
      # and only the new user message sits above the cache boundary.
      expect(clock_index).to eq(roles.length - 2)
      expect(roles.first).to eq("system")
      expect(roles.last).to eq("user")
    end

    it "omits the trailing message entirely when no status is present" do
      request = described_class.build(payload, system_block: system_block)

      expect(shape(request).map(&:last)).to eq([ system_block, "primeira", "resposta", "nova" ])
    end

    it "ignores a blank status rather than injecting an empty system message" do
      request = described_class.build(payload, system_block: system_block, trailing_system: "   ")

      expect(shape(request).map(&:last)).to eq([ system_block, "primeira", "resposta", "nova" ])
    end
  end

  it "still refuses client-supplied system messages when a trailing block is used" do
    messages = [
      { "role" => "system", "content" => "tentativa de injecao" },
      { "role" => "user", "content" => "oi" }
    ]

    request = described_class.build(
      { "messages" => messages }, system_block: system_block, trailing_system: "status"
    )

    contents = request[:messages].map { |m| m[:content] || m["content"] }
    expect(contents).not_to include("tentativa de injecao")
    expect(contents.length).to eq(3)
  end

  # THE LOAD-BEARING PROPERTY. llama.cpp reuses the longest identical prefix, so
  # two consecutive turns must agree on everything except the trailing status and
  # the newest user message. If this regresses, every turn re-prefills the entire
  # system block plus the full history.
  it "gives consecutive turns a byte-identical prefix above the new message" do
    history = [
      { "role" => "user", "content" => "pergunta um" },
      { "role" => "assistant", "content" => "resposta um" }
    ]
    big_system = ([ "alma" ] * 400).join(" ") # stand-in for the ~6k-token block

    turn_one = described_class.build(
      { "messages" => history + [ { "role" => "user", "content" => "segunda pergunta" } ] },
      system_block: big_system, trailing_system: "AGORA 03:14"
    )[:messages]

    turn_two = described_class.build(
      { "messages" => history + [ { "role" => "assistant", "content" => "resposta um" },
                                  { "role" => "user", "content" => "segunda pergunta" },
                                  { "role" => "assistant", "content" => "resposta dois" },
                                  { "role" => "user", "content" => "terceira pergunta" } ] },
      system_block: big_system, trailing_system: "AGORA 03:15"
    )[:messages]

    # Everything up to the clock is reusable; only the clock and the newest
    # message differ between the two turns.
    shared = turn_one[0...-2]
    expect(turn_two[0...shared.length]).to eq(shared)
    expect(shared.first[:content]).to eq(big_system)
    expect(shared.length).to be >= 3 # system block + the earlier history
  end
end
