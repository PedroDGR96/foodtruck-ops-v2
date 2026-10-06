require "rails_helper"

RSpec.describe SpeechToText::Registry do
  around do |example|
    original = ENV["STT_ENABLED"]
    described_class.reset!
    example.run
  ensure
    ENV["STT_ENABLED"] = original
    described_class.reset!
  end

  it "is disabled unless explicitly enabled" do
    ENV["STT_ENABLED"] = nil
    expect(described_class.enabled?).to be(false)

    ENV["STT_ENABLED"] = "1"
    expect(described_class.enabled?).to be(true)
  end

  it "registers and resets a client" do
    client = SpeechToText::MockClient.new(text: "teste")
    described_class.register(:whisper, client)

    expect(described_class.adapter_for(:whisper)).to eq(client)
    described_class.reset!
    expect(described_class.adapter_for(:whisper)).to be_a(SpeechToText::Client)
  end
end
