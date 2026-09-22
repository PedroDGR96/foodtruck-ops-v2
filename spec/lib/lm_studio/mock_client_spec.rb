require "rails_helper"
require Rails.root.join("lib/lm_studio/mock_client")

RSpec.describe LmStudio::MockClient do
  it "returns a 200 with a deterministic OpenAI-shaped reply" do
    mock = described_class.new

    result = mock.chat({ "messages" => [ { "role" => "user", "content" => "oi" } ] })

    expect(result).to be_success
    expect(result.body["choices"].first["message"]["content"]).to eq("Olá, Pedro! 🌗 Estou de vigia.")
    expect(result.body.dig("choices", 0, "message", "reasoning_content")).to be_a(String)
    expect(result.body["model"]).to eq(LmStudio::DEFAULT_MODEL)
  end

  it "records the last payload it received" do
    mock = described_class.new
    payload = { "model" => "bento-mvp", "messages" => [ { "role" => "user", "content" => "oi" } ] }

    mock.chat(payload)

    expect(mock.last_payload).to eq(payload)
  end

  it "serves a custom reply when provided" do
    mock = described_class.new(reply: { "choices" => [ { "message" => { "content" => "personalizado" } } ] })

    result = mock.chat({})

    expect(result.body.dig("choices", 0, "message", "content")).to eq("personalizado")
  end
end
