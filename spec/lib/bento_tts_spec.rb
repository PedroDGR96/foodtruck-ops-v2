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
end
