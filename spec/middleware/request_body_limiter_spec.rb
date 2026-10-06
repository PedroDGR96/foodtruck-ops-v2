require "rails_helper"

RSpec.describe RequestBodyLimiter do
  let(:app) { ->(_env) { [ 200, { "content-type" => "text/plain" }, [ "ok" ] ] } }
  let(:limiter) { described_class.new(app, limit: 10, paths: [ "/v1/chat/files" ]) }

  it "passes POST bodies under the limit through" do
    env = { "REQUEST_METHOD" => "POST", "PATH_INFO" => "/v1/chat/files", "CONTENT_LENGTH" => "5" }
    expect(limiter.call(env).first).to eq(200)
  end

  it "rejects oversized POST bodies with 413 + JSON" do
    env = { "REQUEST_METHOD" => "POST", "PATH_INFO" => "/v1/chat/files", "CONTENT_LENGTH" => "100" }
    status, headers, body = limiter.call(env)

    expect(status).to eq(413)
    expect(headers["content-type"]).to eq("application/json")
    expect(JSON.parse(body.join)).to include("error")
  end

  it "rewinds a declared under-limit body before downstream parsing" do
    received = nil
    downstream = lambda do |env|
      received = env["rack.input"].read
      [ 200, { "content-type" => "text/plain" }, [ "ok" ] ]
    end
    middleware = described_class.new(downstream, limit: 10, paths: [ "/v1/chat/files" ])
    env = {
      "REQUEST_METHOD" => "POST",
      "PATH_INFO" => "/v1/chat/files",
      "CONTENT_LENGTH" => "7",
      "rack.input" => StringIO.new("payload")
    }

    expect(middleware.call(env).first).to eq(200)
    expect(received).to eq("payload")
    expect(env["rack.input"]).not_to be_closed
  end

  it "rejects a missing-length body after consuming only through the limit" do
    input = StringIO.new("x" * 11)
    env = { "REQUEST_METHOD" => "POST", "PATH_INFO" => "/v1/chat/files", "rack.input" => input }

    status, _headers, body = limiter.call(env)

    expect(status).to eq(413)
    expect(input).to be_closed
    expect(JSON.parse(body.join)).to include("error")
  end

  it "rejects a chunked body when its bounded read exceeds the limit" do
    input = StringIO.new("x" * 11)
    env = {
      "REQUEST_METHOD" => "POST",
      "PATH_INFO" => "/v1/chat/files",
      "HTTP_TRANSFER_ENCODING" => "chunked",
      "rack.input" => input
    }

    expect(limiter.call(env).first).to eq(413)
    expect(input).to be_closed
  end

  it "preserves an under-limit chunked body for downstream parsing" do
    received = nil
    downstream = lambda do |env|
      received = env["rack.input"].read
      [ 200, { "content-type" => "text/plain" }, [ "ok" ] ]
    end
    middleware = described_class.new(downstream, limit: 10, paths: [ "/v1/chat/files" ])
    env = {
      "REQUEST_METHOD" => "POST",
      "PATH_INFO" => "/v1/chat/files",
      "HTTP_TRANSFER_ENCODING" => "chunked",
      "rack.input" => StringIO.new("payload")
    }

    expect(middleware.call(env).first).to eq(200)
    expect(received).to eq("payload")
    expect(env["CONTENT_LENGTH"]).to eq("7")
    expect { env["rack.input"].rewind }.not_to raise_error
  end

  it "uses the transcription-specific cap and rewinds a missing-length audio body" do
    received = nil
    downstream = lambda do |env|
      received = env["rack.input"].read
      [ 200, { "content-type" => "text/plain" }, [ "ok" ] ]
    end
    middleware = described_class.new(
      downstream,
      limit: 1,
      limits: { "/v1/chat/transcribe" => 3 },
      paths: [ "/v1/chat/files", "/v1/chat/transcribe" ]
    )
    env = {
      "REQUEST_METHOD" => "POST",
      "PATH_INFO" => "/v1/chat/transcribe",
      "CONTENT_TYPE" => "audio/webm",
      "rack.input" => StringIO.new("abc")
    }

    expect(middleware.call(env).first).to eq(200)
    expect(received).to eq("abc")
    expect(env["CONTENT_LENGTH"]).to eq("3")
    expect { env["rack.input"].rewind }.not_to raise_error
  end

  it "rejects declared and chunked transcription bodies over the per-path cap" do
    middleware = described_class.new(
      ->(_env) { [ 200, {}, [ "ok" ] ] },
      limit: 1,
      limits: { "/v1/chat/transcribe" => 3 },
      paths: [ "/v1/chat/transcribe" ]
    )

    declared = {
      "REQUEST_METHOD" => "POST",
      "PATH_INFO" => "/v1/chat/transcribe",
      "CONTENT_LENGTH" => "4"
    }
    expect(middleware.call(declared).first).to eq(413)

    chunked_input = StringIO.new("abcd")
    chunked = {
      "REQUEST_METHOD" => "POST",
      "PATH_INFO" => "/v1/chat/transcribe",
      "HTTP_TRANSFER_ENCODING" => "chunked",
      "rack.input" => chunked_input
    }
    expect(middleware.call(chunked).first).to eq(413)
    expect(chunked_input).to be_closed
  end

  it "ignores the path on GET and other paths on POST" do
    expect(limiter.call({
      "REQUEST_METHOD" => "GET", "PATH_INFO" => "/v1/chat/files", "CONTENT_LENGTH" => "100"
    }).first).to eq(200)
    expect(limiter.call({
      "REQUEST_METHOD" => "POST", "PATH_INFO" => "/v1/chat/completions", "CONTENT_LENGTH" => "100"
    }).first).to eq(200)
  end
end
