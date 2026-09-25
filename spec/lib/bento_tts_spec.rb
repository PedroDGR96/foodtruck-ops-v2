require "rails_helper"

RSpec.describe BentoTts do
  def stub_espeak(script)
    bin = File.join(Dir.tmpdir, "espeak-stub-#{Process.pid}-#{rand(1_000_000)}")
    File.write(bin, script)
    File.chmod(0o755, bin)
    ENV["ESPEAK_BIN"] = bin
    yield
  ensure
    File.unlink(bin) if bin && File.exist?(bin)
  end

  describe ".detect_lang" do
    it "prefers pt-BR when Portuguese function words dominate" do
      expect(described_class.detect_lang("sim, eu estou aqui e quero sim")).to eq("pt-BR")
    end

    it "prefers en-US when English function words dominate" do
      expect(described_class.detect_lang("the cat and the hat you know")).to eq("en-US")
    end

    it "returns pt-BR when two or more accented characters are present" do
      expect(described_class.detect_lang("abacaxi vermelho não é pão")).to eq("pt-BR")
    end

    it "strips punctuation before counting function words" do
      expect(described_class.detect_lang("sim, que é isso.")).to eq("pt-BR")
    end

    it "returns en-US for empty, punctuation-only, or nil text" do
      expect(described_class.detect_lang("")).to eq("en-US")
      expect(described_class.detect_lang("!!! ... ::")).to eq("en-US")
      expect(described_class.detect_lang(nil)).to eq("en-US")
    end
  end

  describe ".synthesize" do
    around do |example|
      original = ENV["ESPEAK_BIN"]
      pt_url = ENV["TTS_PT_URL"]
      example.run
    ensure
      original.nil? ? ENV.delete("ESPEAK_BIN") : ENV["ESPEAK_BIN"] = original
      pt_url.nil? ? ENV.delete("TTS_PT_URL") : ENV["TTS_PT_URL"] = pt_url
    end

    it "returns a WAV byte string for the detected language" do
      stub_espeak("#!/bin/sh\nprintf 'RIFF%s' \"$3\"\n") do
        expect(described_class.synthesize("sim, você é um bom companheiro"))
          .to eq("RIFFpt-BR+f3")
      end
    end

    it "returns nil when the renderer emits nothing" do
      stub_espeak("#!/bin/sh\nexit 0\n") do
        expect(described_class.synthesize("qualquer coisa")).to be_nil
      end
    end

    it "returns nil when the renderer binary is missing" do
      ENV["ESPEAK_BIN"] = "/nonexistent/espeak-ng"

      expect(described_class.synthesize("oi bento")).to be_nil
    end

    it "keeps espeak-ng in the production image required by the local adapter" do
      dockerfile = Rails.root.join("Dockerfile").read

      expect(dockerfile).to include("FROM base AS production")
      expect(dockerfile).to include("apt-get install --no-install-recommends -y espeak-ng")
    end
  end

  describe ".synthesize via the neural TTS service" do
    around do |example|
      original = ENV["TTS_PT_URL"]
      original_en = ENV["TTS_EN_URL"]
      ENV["TTS_PT_URL"] = "http://127.0.0.1:8123/synthesize"
      ENV["TTS_EN_URL"] = "http://127.0.0.1:8124/synthesize"
      example.run
    ensure
      original.nil? ? ENV.delete("TTS_PT_URL") : ENV["TTS_PT_URL"] = original
      original_en.nil? ? ENV.delete("TTS_EN_URL") : ENV["TTS_EN_URL"] = original_en
    end

    def stub_service(http, code:, body:)
      expect(http).to receive(:request).and_return(Struct.new(:code, :body).new(code, body))
    end

    it "routes pt-BR to the pt-BR daemon and en-US to the en-US daemon" do
      expect(described_class.service_url("pt-BR")).to eq("http://127.0.0.1:8123/synthesize")
      expect(described_class.service_url("en-US")).to eq("http://127.0.0.1:8124/synthesize")
    end

    it "posts the text as JSON to the configured daemon and returns the WAV bytes" do
      request = nil
      http = double("http")
      allow(http).to receive(:request) do |req|
        request = req
        Struct.new(:code, :body).new("200", "RIFFneural")
      end
      allow(Net::HTTP).to receive(:start).and_yield(http)

      expect(described_class.synthesize("hi there")).to eq("RIFFneural")
      expect(request.method).to eq("POST")
      expect(request["Content-Type"]).to eq("application/json")
      expect(JSON.parse(request.body)).to eq("text" => "hi there")
    end

    it "returns nil when the daemon answers a non-2xx status" do
      allow(Net::HTTP).to receive(:start).and_yield(double("http").tap do |http|
        stub_service(http, code: "502", body: '{"error":"synthesis failed"}')
      end)

      expect(described_class.synthesize("oi bento")).to be_nil
    end

    it "falls back to espeak-ng when the daemon refuses the connection" do
      allow(Net::HTTP).to receive(:start).and_raise(Errno::ECONNREFUSED)
      stub_espeak("#!/bin/sh\nprintf 'RIFF%s' \"$3\"\n") do
        expect(described_class.synthesize("sim, você é um bom companheiro")).to eq("RIFFpt-BR+f3")
      end
    end
  end
end
