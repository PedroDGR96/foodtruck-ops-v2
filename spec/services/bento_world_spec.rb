require "rails_helper"

RSpec.describe BentoWorld do
  let(:business) { create(:business, name: "Casa Teste") }

  around do |example|
    previous_host = ENV["BENTO_LAN_HOST"]
    previous_terminal = ENV["BENTO_TERMINAL_PORT"]
    ENV["BENTO_LAN_HOST"] = "10.0.0.9"
    ENV["BENTO_TERMINAL_PORT"] = "3087"
    Tenancy.with_business(business) { example.run }
  ensure
    previous_host.nil? ? ENV.delete("BENTO_LAN_HOST") : ENV["BENTO_LAN_HOST"] = previous_host
    previous_terminal.nil? ? ENV.delete("BENTO_TERMINAL_PORT") : ENV["BENTO_TERMINAL_PORT"] = previous_terminal
  end

  describe ".facts" do
    it "expõe a topologia e o hoje sem depender de rede" do
      facts = described_class.facts(mode: "fast")

      expect(facts["machine"]).to be_present
      expect(facts["lan_host"]).to eq("10.0.0.9")
      expect(facts["terminal_port"]).to eq("3087")
      expect(facts["terminal_url"]).to eq("http://10.0.0.9:3087")
      expect(facts["engine_url"]).to eq(ENV.fetch("LM_STUDIO_URL", LmStudio::DEFAULT_URL))
      expect(facts["primary_model"]).to eq(ENV.fetch("BENTO_ENGINE_MODEL", LmStudio::DEFAULT_MODEL))
      expect(facts["spares"]).to be_present
      expect(facts["root"]).to eq(BentoRuntimeDir.root.to_s)
      expect(%w[true false]).to include(facts["root_writable"].to_s)
      expect(facts["business"]).to eq("Casa Teste")
      expect(facts["business_short_id"]).to eq(business.id.to_s[0, 8])
      expect(facts["mode"]).to eq("fast")
      expect(facts["date"]).to match(%r{\A\d{2}/\d{2}/\d{4}\z})
      expect(BentoWorld::WEEKDAYS).to include(facts["weekday"])
      expect(facts["now_utc"]).to match(/\A\d{2}:\d{2}\z/)
      expect(facts["build"]).to eq(BentoBuild::SHA)
      expect(%w[on off]).to include(facts["stt"])
    end
  end

  describe ".line" do
    it "conta por extenso onde está" do
      line = described_class.line(mode: "smart")

      expect(line).to include("Máquina:")
      expect(line).to include("10.0.0.9:3087")
      expect(line).to include("Casa Teste (")
      expect(line).to include("Hoje:")
      expect(line).to include("modo smart")
    end
  end

  describe ".block" do
    it "combina separador, linha e manifesto de ferramentas" do
      block = described_class.block(mode: "smart")

      expect(block).to include(BentoWorld::WORLD_SEPARATOR)
      expect(block).to include("Máquina:")
      expect(block).to include("@tool:world")
      expect(block).to include("@tool:web_search")
      expect(block).to include("@tool:memory_add")
    end
  end
end
