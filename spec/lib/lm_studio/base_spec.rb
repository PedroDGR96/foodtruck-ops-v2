require "rails_helper"
require Rails.root.join("lib/lm_studio/base")

RSpec.describe LmStudio::Base do
  it "does not implement chat" do
    expect { described_class.new.chat({}) }.to raise_error(NotImplementedError)
  end

    it "defines the engine defaults" do
      expect(LmStudio::DEFAULT_URL).to eq("http://host.docker.internal:8000")
      expect(LmStudio::DEFAULT_MODEL).to eq("qwen3.8-27b-uncensored-hauhaucs-aggressive-mtp")
        # 900s was generous enough never to cut a long answer and long enough to
        # hide a hung server: with worker concurrency 2, two stuck generations held
        # every slot for a quarter of each. Raised to 300 when the token ceiling
        # moved to 40_000 -- the timeout has to outlast the budget it protects, or a
        # longer allowance just gets killed mid-answer and handed to a fallback.
        expect(LmStudio::DEFAULT_TIMEOUT).to eq(300)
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
