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
end
