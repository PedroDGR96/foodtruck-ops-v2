require "rails_helper"
require Rails.root.join("lib/speech_to_text/client")

RSpec.describe SpeechToText::Client do
  around do |example|
    original_url = ENV["STT_URL"]
    example.run
  ensure
    ENV["STT_URL"] = original_url
  end

  it "defaults to the host daemon URL and timeout" do
    client = described_class.new

    expect(client.base_url).to eq("http://host.docker.internal:8091")
    expect(client.read_timeout).to eq(120)
  end

  it "posts raw audio with its content type and parses the response" do
    response = double(code: "200", body: '{"text":"olá bento"}')
    last_request = nil
    http = double
    allow(http).to receive(:request) { |request| last_request = request; response }
    allow(Net::HTTP).to receive(:start).and_yield(http)

    result = described_class.new(base_url: "http://stt.example:8091").transcribe("audio", content_type: "audio/mp4")

    expect(result).to be_success
    expect(result.body).to eq("text" => "olá bento")
    expect(last_request.uri.to_s).to eq("http://stt.example:8091/inference")
    expect(last_request["Content-Type"]).to eq("audio/mp4")
    expect(last_request.body).to eq("audio")
  end

  it "passes through upstream failures" do
    response = double(code: "503", body: '{"error":{"message":"busy"}}')
    http = double(request: response)
    allow(Net::HTTP).to receive(:start).and_yield(http)

    result = described_class.new.transcribe("audio", content_type: "audio/webm")

    expect(result.status).to eq(503)
    expect(result.body.dig("error", "message")).to eq("busy")
  end

  it "maps transport failures to 502" do
    allow(Net::HTTP).to receive(:start).and_raise(Net::ReadTimeout.new("timed out"))

    result = described_class.new.transcribe("audio", content_type: "audio/webm")

    expect(result.status).to eq(502)
    expect(result.body.dig("error", "message")).to start_with("STT unavailable:")
  end

  it "passes through non-JSON bodies" do
    response = double(code: "500", body: "upstream failed")
    http = double(request: response)
    allow(Net::HTTP).to receive(:start).and_yield(http)

    result = described_class.new.transcribe("audio", content_type: "audio/webm")

    expect(result.status).to eq(500)
    expect(result.body).to eq("upstream failed")
  end
end
