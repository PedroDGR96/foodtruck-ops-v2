require "rails_helper"
require Rails.root.join("lib/lm_studio/base")

RSpec.describe LmStudio::Base do
  it "does not implement chat" do
    expect { described_class.new.chat({}) }.to raise_error(NotImplementedError)
  end

  it "defines the engine defaults" do
    expect(LmStudio::DEFAULT_URL).to eq("http://host.docker.internal:8000")
    expect(LmStudio::DEFAULT_MODEL).to eq("qwen3.8-27b-uncensored-hauhaucs-aggressive-mtp")
    expect(LmStudio::DEFAULT_TIMEOUT).to eq(900)
  end

  it "accepts any 2xx as success and nothing else" do
    expect(LmStudio::Response.new(200, {})).to be_success
    expect(LmStudio::Response.new(201, {})).to be_success
    expect(LmStudio::Response.new(204, {})).to be_success
    expect(LmStudio::Response.new(300, {})).not_to be_success
    expect(LmStudio::Response.new(401, {})).not_to be_success
    expect(LmStudio::Response.new(502, {})).not_to be_success
    expect(LmStudio::Response.new(502, {})).to have_attributes(status: 502, body: {})
  end

  it "defines a domain error" do
    expect(LmStudio::Error).to be < StandardError
  end
end
