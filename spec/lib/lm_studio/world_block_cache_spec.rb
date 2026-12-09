require "rails_helper"
require Rails.root.join("lib/lm_studio/request_builder")

# The world block sat at the END of the system block and carried a clock to the
# minute. That is the worst possible place for it: llama.cpp reuses the longest
# identical PREFIX, so a per-minute change there pushed the entire message
# history — the biggest and most reusable part of the prompt — outside the cache.
#
# Only ONE of the seven world facts is volatile within a conversation. The rest,
# including the date, are stable for a day or more and must stay put.
RSpec.describe BentoWorld, "cacheable prefix" do
  let(:business) { create(:business) }
  let(:world) { described_class.new(business: business, mode: "smart") }

  it "no longer puts a per-minute clock in the cacheable line" do
    Tenancy.with_business(business) do
      # Checked on the "Hoje:" fragment specifically — a bare /\d\d:\d\d/ would
      # false-positive on the LAN address (192.168.0.172:3087).
      hoje = world.line[/Hoje: [^.]*\./]
      expect(hoje).to be_present
      expect(hoje).not_to match(/\d\d:\d\d/)
    end
  end

  it "still tells her the date and weekday, which only change daily" do
    Tenancy.with_business(business) do
      expect(world.line).to include(Date.today.strftime("%d/%m/%Y"))
      expect(world.line).to include("Hoje:")
    end
  end

  it "keeps the static world facts where they were" do
    Tenancy.with_business(business) do
      # Topology only appears for Bento. The cacheable static facts that remain
      # for every profile are house/date/mode/files/stt/tts/build. "Máquina:",
      # "Terminal/telefone:" and "Raiz de arquivos:" are the gated topology lines
      # and must NOT appear for non-Bento profiles. For this spec's business, we
      # want to assert that a non-Bento's line still contains the stable house
      # facts, so we switch the business to be non-Bento.
      allow(BentoProfile).to receive(:bento_business_id).and_return(SecureRandom.uuid)
      expect(world.line).to include("Casa:")
      expect(world.line).to include("Hoje:")
    end
  end

  it "exposes the time of day separately, for the volatile tail" do
    Tenancy.with_business(business) do
      expect(world.clock).to match(/Agora: \d\d:\d\d UTC/)
    end
  end

  it "leaves the line byte-identical across calls inside the same minute" do
    Tenancy.with_business(business) do
      expect(world.line).to eq(described_class.new(business: business, mode: "smart").line)
    end
  end
end
