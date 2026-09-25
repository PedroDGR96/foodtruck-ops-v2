require "rails_helper"

RSpec.describe BentoTts do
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
      example.run
    ensure
      original.nil? ? ENV.delete("ESPEAK_BIN") : ENV["ESPEAK_BIN"] = original
    end

    def stub_espeak(script)
      bin = File.join(Dir.tmpdir, "espeak-stub-#{Process.pid}-#{rand(1_000_000)}")
      File.write(bin, script)
      File.chmod(0o755, bin)
      ENV["ESPEAK_BIN"] = bin
      yield
    ensure
      File.unlink(bin) if bin && File.exist?(bin)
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
end
