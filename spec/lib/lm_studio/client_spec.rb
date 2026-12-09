require "rails_helper"
require Rails.root.join("lib/lm_studio/client")

RSpec.describe LmStudio::Client do
  around do |example|
    original_url = ENV["LM_STUDIO_URL"]
    example.run
  ensure
    ENV["LM_STUDIO_URL"] = original_url
  end

      it "defaults to the engine URL and a 300s read timeout" do
        client = described_class.new

        expect(client.base_url).to eq("http://host.docker.internal:8000")
        expect(client.read_timeout).to eq(300)
      end

  it "respects LM_STUDIO_URL and a custom timeout" do
    ENV["LM_STUDIO_URL"] = "http://engine.example:8123"

    client = described_class.new(read_timeout: 60)

    expect(client.base_url).to eq("http://engine.example:8123")
    expect(client.read_timeout).to eq(60)
  end

  it "posts a JSON chat completion and returns the parsed body with status" do
    response = double(code: "200", body: '{"choices":[{"message":{"content":"ok"}}]}')
    last_request = nil
    http = double(request: nil)
    allow(http).to receive(:request) { |request| last_request = request; response }
    allow(Net::HTTP).to receive(:start).and_yield(http)

    result = described_class.new(base_url: "http://engine.example:8123").chat({ "model" => "x" })

    expect(result).to be_success
    expect(result.body["choices"].first["message"]["content"]).to eq("ok")
    expect(last_request.uri.to_s).to eq("http://engine.example:8123/v1/chat/completions")
    expect(last_request["Content-Type"]).to eq("application/json")
    expect(last_request["Accept"]).to eq("application/json")
    expect(JSON.parse(last_request.body)).to eq({ "model" => "x" })
  end

  it "bounds connect, write, and read timeouts on the upstream request" do
    received = nil
    allow(Net::HTTP).to receive(:start) do |*args, **kwargs, &block|
      received = kwargs
      block.call(double(request: double(code: "200", body: "{}")))
    end

    described_class.new(base_url: "http://engine.example:8123", read_timeout: 45).chat({})

    expect(received).to include(open_timeout: 45, read_timeout: 45, write_timeout: 45)
  end

  it "passes through upstream error bodies without raising" do
    response = double(code: "502", body: '{"error":{"message":"mi50: at concurrency limit"}}')
    http = double(request: response)
    allow(Net::HTTP).to receive(:start).and_yield(http)

    result = described_class.new.chat({})

    expect(result.status).to eq(502)
    expect(result.body.dig("error", "message")).to eq("mi50: at concurrency limit")
    expect(result).not_to be_success
  end

  it "maps transport failures to a 502" do
    allow(Net::HTTP).to receive(:start).and_raise(Net::ReadTimeout.new("timed out"))

    result = described_class.new.chat({})

    expect(result.status).to eq(502)
    expect(result.body.dig("error", "message")).to start_with("upstream unavailable:")
  end

  it "passes through non-JSON bodies" do
    response = double(code: "500", body: "<html>oops")
    http = double(request: response)
    allow(Net::HTTP).to receive(:start).and_yield(http)

    result = described_class.new.chat({})

    expect(result.status).to eq(500)
    expect(result.body).to eq("<html>oops")
  end
end
