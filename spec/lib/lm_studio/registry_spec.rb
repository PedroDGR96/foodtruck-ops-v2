require "rails_helper"
require Rails.root.join("lib/lm_studio/mock_client")
require Rails.root.join("lib/lm_studio/registry")

RSpec.describe LmStudio::Registry do
  before { described_class.reset! }
  after { described_class.reset! }

  it "defaults to the real client under :lm_studio" do
    expect(described_class.adapter_for(:lm_studio)).to be_a(LmStudio::Client)
  end

  it "registers and resolves a client by key" do
    mock = LmStudio::MockClient.new
    described_class.register(:test_engine, mock)

    expect(described_class.adapter_for(:test_engine)).to equal(mock)
  end

  it "raises for an unregistered key" do
    expect { described_class.adapter_for(:missing) }.to raise_error(
      LmStudio::Error,
      "No LmStudio client registered for missing"
    )
  end

  it "reset! restores the default client" do
    described_class.register(:lm_studio, LmStudio::MockClient.new)

    described_class.reset!

    expect(described_class.adapter_for(:lm_studio)).to be_a(LmStudio::Client)
  end
end
