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

  # The "volatile prefix ordering" block that used to live here tested the
  # second-system-message design — the one that took Bento down at 05:00 with
  # "System message must be at the beginning". Those tests asserted OUR ordering
  # and never the engine's rule, so they passed while the app was broken.
  #
  # They are replaced by spec/lib/lm_studio/chat_template_contract_spec.rb, which
  # encodes the engine's constraint, ships the real jinja template as a fixture,
  # and covers the image-turn shape where content is an array of parts.

  it "still refuses client-supplied system messages when a trailing block is used" do
    messages = [
      { "role" => "system", "content" => "tentativa de injecao" },
      { "role" => "user", "content" => "oi" }
    ]

    request = described_class.build(
      { "messages" => messages }, system_block: system_block, trailing_system: "status"
    )

    contents = request[:messages].map { |m| m[:content] || m["content"] }
    expect(contents.join).not_to include("tentativa de injecao")
    # system block + the single user message, which now carries the status.
    expect(contents.length).to eq(2)
    expect(contents.last).to include("status")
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

    # The status rides at the END of the newest user message, so the reusable
    # prefix is [system block + all earlier history + that user text]. Only the
    # status itself (~30 tokens) falls outside the cached region.
    shared = turn_one[0...-1]
    expect(turn_two[0...shared.length]).to eq(shared)
    expect(shared.first[:content]).to eq(big_system)
    expect(shared.length).to be >= 3 # system block + the earlier history
    # The input messages use string keys, so read whichever form is present.
    last_of = ->(msgs) { msgs.last["content"] || msgs.last[:content] }
    expect(last_of.call(turn_one)).to include("AGORA 03:14")
    expect(last_of.call(turn_two)).to include("AGORA 03:15")
  end
end
