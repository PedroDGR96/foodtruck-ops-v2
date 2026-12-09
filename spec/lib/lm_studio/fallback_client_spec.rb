require "rails_helper"
require Rails.root.join("lib/lm_studio/mock_client")
require Rails.root.join("lib/lm_studio/fallback_client")

RSpec.describe LmStudio::FallbackClient do
  let(:image_payload) do
    {
      "model" => "bento-mvp",
      "messages" => [
        { "role" => "user", "content" => [
          { "type" => "text", "text" => "o que há na foto?" },
          { "type" => "image_url", "image_url" => { "url" => "data:image/png;base64,AAAA" } }
        ] }
      ]
    }
  end

  let(:text_payload) do
    { "model" => "bento-mvp", "messages" => [ { "role" => "user", "content" => "resumo do dia" } ] }
  end

  def stub_client(status:, reply: nil)
    LmStudio::MockClient.new(status: status, reply: reply || { "ok" => true })
  end

  it "does not call any spare when the primary answers successfully" do
    spare = stub_client(status: 200)
    primary = stub_client(status: 201)
    client = described_class.new(primary: primary, spares: [ { model: "spare", client: spare } ])

    reply = client.chat(text_payload)

    expect(reply).to be_success
    expect(spare.last_payload).to be_nil
  end

  it "starts Fast text at .245 and continues to .85 without calling 27B" do
    primary = stub_client(status: 200)
    first = stub_client(status: 502)
    second = stub_client(status: 200)
    client = described_class.new(
      primary: primary,
      spares: [
        { model: "qwen3.8-9b-distill-uncensored-heretic", client: first, vision: true },
        { model: "qwen3.8-9b-heretic-uncensored-nvfp4", client: second, vision: true }
      ]
    )

    reply = Current.set(chat_mode: "fast") { client.chat(text_payload) }

    expect(reply.status).to eq(200)
    expect(primary.last_payload).to be_nil
    expect(first.last_payload["model"]).to eq("qwen3.8-9b-distill-uncensored-heretic")
    expect(second.last_payload["model"]).to eq("qwen3.8-9b-heretic-uncensored-nvfp4")
  end

  it "keeps Fast vision on the .245 then .85 vision-capable chain" do
    primary = stub_client(status: 200)
    first = stub_client(status: 502)
    second = stub_client(status: 200)
    client = described_class.new(
      primary: primary,
      spares: [
        { model: "qwen3.8-9b-distill-uncensored-heretic", client: first, vision: true },
        { model: "qwen3.8-9b-heretic-uncensored-nvfp4", client: second, vision: true }
      ]
    )

    reply = Current.set(chat_mode: "fast") { client.chat(image_payload) }

    expect(reply.status).to eq(200)
    expect(primary.last_payload).to be_nil
    expect(first.last_payload["messages"]).to eq(image_payload["messages"])
    expect(second.last_payload["model"]).to eq("qwen3.8-9b-heretic-uncensored-nvfp4")
  end

  it "keeps Smart vision on 27B before the approved chain" do
    primary = stub_client(status: 502)
    first = stub_client(status: 200)
    client = described_class.new(
      primary: primary,
      spares: [ { model: "qwen3.8-9b-heretic-uncensored-nvfp4", client: first, vision: true } ]
    )

    reply = Current.set(chat_mode: "smart") { client.chat(image_payload) }

    expect(reply.status).to eq(200)
    expect(primary.last_payload["messages"]).to eq(image_payload["messages"])
    expect(first.last_payload["model"]).to eq("qwen3.8-9b-heretic-uncensored-nvfp4")
  end

  it "retries the spare once when the primary answers 502, swapping the model" do
    spare = stub_client(status: 200)
    client = described_class.new(primary: stub_client(status: 502), spares: [ { model: "spare-nvfp4", client: spare } ])
    expect(spare).to receive(:chat).once.and_call_original

    reply = client.chat(text_payload)

    expect(reply.status).to eq(200)
    expect(spare.last_payload["model"]).to eq("spare-nvfp4")
    expect(spare.last_payload["messages"]).to eq(text_payload["messages"])
  end

  it "retries the first spare when the primary answers 429" do
    spare = stub_client(status: 200)
    client = described_class.new(primary: stub_client(status: 429), spares: [ { model: "spare", client: spare } ])

    reply = client.chat(text_payload)

    expect(reply.status).to eq(200)
    expect(spare.last_payload["model"]).to eq("spare")
  end

  it "continues to the second spare when the first spare answers 429" do
    first = stub_client(status: 429)
    second = stub_client(status: 200)
    client = described_class.new(
      primary: stub_client(status: 502),
      spares: [ { model: "first", client: first }, { model: "second", client: second } ]
    )

    reply = client.chat(text_payload)

    expect(reply.status).to eq(200)
    expect(first.last_payload["model"]).to eq("first")
    expect(second.last_payload["model"]).to eq("second")
  end

  it "continues to the second spare when the first spare answers 503 (busy slot)" do
    first = stub_client(status: 503, reply: { "error" => "no slot available" })
    second = stub_client(status: 200)
    client = described_class.new(
      primary: stub_client(status: 502),
      spares: [ { model: "first", client: first }, { model: "second", client: second } ]
    )

    reply = client.chat(text_payload)

    expect(reply.status).to eq(200)
    expect(first.last_payload["model"]).to eq("first")
    expect(second.last_payload["model"]).to eq("second")
  end

  it "treats a 503 from the primary as retryable and falls back to a spare" do
    spare = stub_client(status: 200)
    client = described_class.new(primary: stub_client(status: 503), spares: [ { model: "spare", client: spare } ])

    reply = client.chat(text_payload)

    expect(reply.status).to eq(200)
    expect(spare.last_payload["model"]).to eq("spare")
  end

  it "preserves a terminal 429 body and status after the full chain fails" do
    first = stub_client(status: 429, reply: { "error" => "first 429" })
    second = stub_client(status: 429, reply: { "error" => "final 429" })
    client = described_class.new(
      primary: stub_client(status: 429),
      spares: [ { model: "first", client: first }, { model: "second", client: second } ]
    )

    reply = client.chat(text_payload)

    expect(reply.status).to eq(429)
    expect(reply.body).to eq({ "error" => "final 429" })
  end

  it "does not fall back on an arbitrary 4xx response" do
    spare = stub_client(status: 200)
    client = described_class.new(primary: stub_client(status: 401), spares: [ { model: "spare", client: spare } ])

    reply = client.chat(text_payload)

    expect(reply.status).to eq(401)
    expect(spare.last_payload).to be_nil
  end
  it "walks the whole chain and passes through the final 502 body when every spare fails" do
    first = stub_client(status: 502, reply: { "error" => "first" })
    second = stub_client(status: 502, reply: { "error" => "final" })
    client = described_class.new(
      primary: stub_client(status: 502),
      spares: [ { model: "a", client: first }, { model: "b", client: second } ]
    )
    expect(first).to receive(:chat).once.and_call_original
    expect(second).to receive(:chat).once.and_call_original

    reply = client.chat(text_payload)

    expect(reply.status).to eq(502)
    expect(reply.body).to eq({ "error" => "final" })
    expect(first.last_payload["model"]).to eq("a")
    expect(second.last_payload["model"]).to eq("b")
  end

  # The blackout on 2026-09-30 was not a status the router could see. The primary
  # held its GPU at 100% and stopped answering, so the request died on the read
  # timeout rather than returning 429/502/503. This pins the two halves that turn
  # that hang into a silent queue: the transport failure becomes a retryable 502,
  # and a retryable 502 routes to a spare. Without both, two hung generations
  # held every worker slot and messages sat at generation_status "queued".
  it "falls back to a spare when the primary transport fails without answering" do
    spare = stub_client(status: 200)
    failing = Class.new do
      def chat(_payload)
        # Exactly what LmStudio::Client returns when Net::ReadTimeout escapes.
        LmStudio::Response.new(502, { "error" => { "message" => "upstream unavailable: execution expired" } })
      end
    end.new
    client = described_class.new(primary: failing, spares: [ { model: "spare-nvfp4", client: spare } ])

    reply = client.chat(text_payload)

    expect(reply).to be_success
    expect(spare.last_payload["model"]).to eq("spare-nvfp4")
  end

  it "uses vision-capable spares for image payloads" do
    spare = stub_client(status: 200)
    client = described_class.new(primary: stub_client(status: 429), spares: [ { model: "qwen3.8-9b-heretic-uncensored-nvfp4", client: spare, vision: true } ])

    reply = client.chat(image_payload)

    expect(reply.status).to eq(200)
    expect(spare.last_payload["model"]).to eq("qwen3.8-9b-heretic-uncensored-nvfp4")
    expect(spare.last_payload["messages"]).to eq(image_payload["messages"])
  end

  it "skips text-only spares and continues through later vision spares on 429/502" do
    primary = stub_client(status: 502)
    text_only = stub_client(status: 429)
    first_vision = stub_client(status: 502)
    second_vision = stub_client(status: 200)
    client = described_class.new(
      primary: primary,
      spares: [
        { model: "text-only", client: text_only, vision: false },
        { model: "vision-first", client: first_vision, vision: true },
        { model: "vision-second", client: second_vision, vision: true }
      ]
    )

    reply = client.chat(image_payload)

    expect(reply.status).to eq(200)
    expect(text_only.last_payload).to be_nil
    expect(first_vision.last_payload["model"]).to eq("vision-first")
    expect(second_vision.last_payload["model"]).to eq("vision-second")
  end

  it "does not send image payloads to text-only spares" do
    spare = stub_client(status: 200)
    client = described_class.new(primary: stub_client(status: 429), spares: [ { model: "text-only", client: spare, vision: false } ])

    reply = client.chat(image_payload)

    expect(reply.status).to eq(429)
    expect(spare.last_payload).to be_nil
  end

  it "parses bare and url-suffixed spare specs from the env" do
    specs = described_class.parse_specs(
      " qwen@http://192.168.0.85:8000, qwen2 "
    )

    expect(specs).to eq([
      { model: "qwen", url: "http://192.168.0.85:8000" },
      { model: "qwen2", url: LmStudio::DEFAULT_URL }
    ])
  end

  it "detects images in payloads with symbol or string keys" do
    expect(described_class.payload_has_image?(image_payload)).to be(true)
    expect(described_class.payload_has_image?(text_payload)).to be(false)
  end

  it "builds the approved .245 then .85 default chain" do
    client = described_class.from_env

    expect(client.spares.map { |spare| spare[:model] }).to eq([
      "qwen3.8-9b-distill-uncensored-heretic",
      "qwen3.8-9b-heretic-uncensored-nvfp4"
    ])
    expect(client.spares.map { |spare| spare[:client].base_url }).to eq([
      "http://192.168.0.245:1234",
      "http://192.168.0.85:1234"
    ])
  end

  it "builds an empty chain from an empty env" do
    client = described_class.from_env("")

    expect(client.spares).to be_empty
  end
end
