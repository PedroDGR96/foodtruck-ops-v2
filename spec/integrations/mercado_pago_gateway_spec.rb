require "rails_helper"

RSpec.describe MercadoPagoGateway, type: :model do
  let(:settings) { { access_token: "TEST_TOKEN_123", currency: "BRL" } }

  describe "merchant helpers" do
    it "returns a failure on missing credentials" do
      res = described_class.authorize(settings: {}, amount: 10.0, order_id: "o1", metadata: {})
      expect(res[:success]).to be false
      expect(res[:message]).to include("credentials missing")
    end
  end

  describe "stubbed HTTP" do
    before do
      allow(described_class).to receive(:request).and_return(
        { success: true, data: { "id" => "mp_1", "status" => "authorized", "transaction_amount" => 10.0 } }
      )
    end

    it "authorizes with a card token" do
      res = described_class.authorize(settings: settings, amount: 10.0, order_id: "o1",
                                      metadata: { card_token: "tok", source: "spec" })
      expect(res[:success]).to be true
      expect(res[:metadata][:auth_token]).to eq("mp_1")
    end

    it "captures" do
      res = described_class.capture(settings: settings, order_id: "o1", auth_token: "mp_1")
      expect(res[:success]).to be true
    end

    it "refunds (stubbed success)" do
      allow(described_class).to receive(:request).and_return({ success: true, data: {} })
      res = described_class.refund(settings: settings, amount: 10.0, order_id: "o1")
      expect(res[:success]).to be true
    end

    it "returns status data when results present" do
      allow(described_class).to receive(:request).and_return(
        { success: true, data: { "results" => [ { "status" => "approved", "transaction_amount" => 10.0 } ] } }
      )
      res = described_class.status(settings: settings, order_id: "o1")
      expect(res[:success]).to be true
      expect(res[:data][:captured]).to be true
    end

    it "test_connection succeeds when payment_methods loads" do
      allow(described_class).to receive(:request).and_return({ success: true, data: [] })
      res = described_class.test_connection(settings: settings)
      expect(res[:success]).to be true
    end
  end

  describe "failure paths" do
    before do
      allow(described_class).to receive(:request).and_return(
        { success: false, message: "HTTP 400: bad" }
      )
    end

    it "propagates failures on authorize" do
      res = described_class.authorize(settings: settings, amount: 10.0, order_id: "o1", metadata: {})
      expect(res[:success]).to be false
    end

    it "returns decline-style message redacted" do
      allow(described_class).to receive(:request).and_raise(StandardError.new("boom TEST_TOKEN_123"))
      res = described_class.authorize(settings: settings, amount: 10.0, order_id: "o1", metadata: {})
      expect(res[:message]).to include("[REDACTED]")
    end

    it "redacts the token on every operation that reaches the network" do
      allow(described_class).to receive(:request).and_raise(StandardError.new("boom TEST_TOKEN_123"))

      messages = [
        described_class.test_connection(settings: settings),
        described_class.capture(settings: settings, order_id: "o1", auth_token: "mp_1"),
        described_class.refund(settings: settings, amount: 10.0, order_id: "o1"),
        described_class.status(settings: settings, order_id: "o1")
      ]

      aggregate_failures "redaction on every operation" do
        messages.each do |result|
          expect(result[:message]).to include("[REDACTED]")
          expect(result[:message]).not_to include("TEST_TOKEN_123")
        end
      end
    end
  end

  describe ".request (the real HTTP seam)" do
    let(:http_double) { instance_double(Net::HTTP) }

    # Net::HTTPResponse is not a Net::HTTPSuccess, and the adapter branches on
    # that class, so the stub has to be the real subclass for the success path.
    def build_response(body:, code: "200", message: "OK")
      response = if code == "200"
        Net::HTTPSuccess.new("1.1", code, message)
      else
        Net::HTTPResponse::CODE_TO_OBJ[code].new("1.1", code, message)
      end
      allow(response).to receive(:body).and_return(body)
      response
    end

    before do
      allow(Net::HTTP).to receive(:new).and_return(http_double)
      allow(http_double).to receive(:use_ssl=)
      allow(http_double).to receive(:open_timeout=)
      allow(http_double).to receive(:read_timeout=)
    end

    it "sends the bearer token and the JSON body, and parses a success" do
      allow(http_double).to receive(:request).and_return(build_response(body: '{"id":"mp_1"}'))

      result = described_class.request(:post, "/v1/payments", "tok", { amount: 1 })

      expect(result).to eq({ success: true, data: { "id" => "mp_1" } })
      expect(http_double).to have_received(:request) do |req|
        expect(req["Authorization"]).to eq("Bearer tok")
        expect(req["Content-Type"]).to eq("application/json")
        expect(req.body).to eq({ amount: 1 }.to_json)
      end
    end

    it "omits the body when none is given" do
      allow(http_double).to receive(:request).and_return(build_response(body: "{}"))

      described_class.request(:get, "/v1/payments", "tok")

      expect(http_double).to have_received(:request) do |req|
        expect(req.body).to be_nil
      end
    end

    it "builds a request for every supported verb" do
      sent = []
      allow(http_double).to receive(:request) { |req| sent << req; build_response(body: "{}") }

      {
        get: Net::HTTP::Get,
        post: Net::HTTP::Post,
        put: Net::HTTP::Put,
        patch: Net::HTTP::Patch,
        delete: Net::HTTP::Delete
      }.each do |verb, klass|
        described_class.request(verb, "/v1/payments", "tok")

        expect(sent.last).to be_a(klass)
      end
    end

    it "raises on an unsupported verb" do
      expect { described_class.request(:trace, "/v1/payments", "tok") }
        .to raise_error(ArgumentError, /unsupported method/)
    end

    it "reports a non-success response with the upstream message" do
      allow(http_double).to receive(:request)
        .and_return(build_response(body: '{"message":"invalid card"}', code: "400", message: "Bad Request"))

      result = described_class.request(:post, "/v1/payments", "tok", {})

      expect(result[:success]).to be false
      expect(result[:message]).to eq("HTTP 400: invalid card")
    end

    it "falls back to the response message when the body has none" do
      allow(http_double).to receive(:request)
        .and_return(build_response(body: "{}", code: "500", message: "Internal Server Error"))

      result = described_class.request(:post, "/v1/payments", "tok", {})

      expect(result[:message]).to eq("HTTP 500: Internal Server Error")
    end

    it "treats an unparseable body as an empty payload" do
      allow(http_double).to receive(:request).and_return(build_response(body: "not json"))

      result = described_class.request(:get, "/v1/payments", "tok")

      expect(result).to eq({ success: true, data: {} })
    end

    it "re-raises a transport error" do
      allow(http_double).to receive(:request).and_raise(Net::OpenTimeout.new("timed out"))

      expect { described_class.request(:get, "/v1/payments", "tok") }
        .to raise_error(Net::OpenTimeout)
    end
  end
end
