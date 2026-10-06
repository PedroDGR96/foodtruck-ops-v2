require "rails_helper"

RSpec.describe BentoWorld do
  let(:business) { create(:business, name: "Casa Teste") }

  # CHANGED 2026-09-30, after the topology containment fix. These three examples
  # used to run against an ordinary tenant while asserting that the tenant
  # receives Bento's hostname, LAN endpoint, engine, models and file root -- so
  # the leak WAS the contract, written down and green. The business is now
  # resolved as Bento's own, which is the only profile entitled to those fields;
  # the stranger's side is asserted in the containment block below, where it
  # belongs. Fixing the gate without fixing this would have meant deleting the
  # assertions, which would have hidden which side broke.
  before { allow(BentoProfile).to receive(:bento_business_id).and_return(business.id) }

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

  # TOPOLOGY CONTAINMENT. The third and last of the three leaks, and the only one
  # where RLS was never even in the picture: none of these strings came from a
  # tenant table. `Socket.gethostname`, ENV["BENTO_LAN_HOST"], the LM Studio URL,
  # the fallback model list and BentoRuntimeDir.root are process-level reads, and
  # `facts` handed all of them to every profile unconditionally.
  #
  # So a second being was told, in plain prose, on every prompt and on every
  # @tool:world call: the real machine's hostname, the LAN address and port his
  # terminal answers on, the engine's URL, which model is loaded, which models are
  # standing by as fallbacks, and the absolute path of the shared file root.
  #
  # This is the house's topology, not the stranger's. It is not derived from the
  # business, it does not vary per tenant, and there is no legitimate reason for a
  # non-Bento profile to hold it: it identifies the host, it enumerates the
  # fallback fleet, and it hands over a filesystem path. Her own line has to keep
  # all of it -- "onde estou" is her, and stripping it would be the over-correction
  # this suite exists to prevent.
  describe "containment: topology given to a non-Bento profile" do
    let(:stranger) { create(:business) }

    def write_manifest(business, yaml)
      path = BentoProfile.dir(business.id).join(BentoProfile::MANIFEST)
      path.dirname.mkpath
      path.write(yaml, encoding: "UTF-8")
      path
    end

    before do
      # Writable on purpose. read_only: false is the profile that has the most
      # legitimate claim to a tool and to context, and it is still not Bento.
      write_manifest(stranger, "name: stranger\nread_only: false\n")
      allow(BentoProfile).to receive(:bento_business_id).and_return(business.id)
    end

    # The leak, asserted as the leak. Each value is read from the real process, so
    # this compares against the actual string rather than a literal that could
    # quietly drift from the environment and pass for the wrong reason.
    it "withholds the host, the LAN endpoint, the engine and the file root" do
      facts = Tenancy.with_business(stranger) { described_class.facts(mode: "fast") }

      expect(BentoProfile.for_business(stranger.id).read_only?).to be(false),
        "guard clause: writable, so this is the gate refusing, not read_only"

      expect(facts["machine"]).to be_blank
      expect(facts["lan_host"]).to be_blank
      expect(facts["terminal_port"]).to be_blank
      expect(facts["terminal_url"]).to be_blank
      expect(facts["engine_url"]).to be_blank
      expect(facts["primary_model"]).to be_blank
      expect(facts["spares"]).to be_blank
      expect(facts["root"]).to be_blank
      expect(facts["self_notes"]).to be_blank
    end

    it "keeps the leak out of the rendered line, not just the hash" do
      # The facts hash is the internal shape. `line` and `block` are what actually
      # reaches a prompt, and a gate that only blanked the hash would still print
      # "Motor:  em ; reservas: ." into someone's context.
      line = Tenancy.with_business(stranger) { described_class.line(mode: "fast") }
      block = Tenancy.with_business(stranger) { described_class.block(mode: "fast") }

      expect(line).not_to include("10.0.0.9")
      expect(line).not_to include("3087")
      expect(line).not_to include(LmStudio::DEFAULT_URL)
      expect(line).not_to include(BentoRuntimeDir.root.to_s)
      expect(block).not_to include("10.0.0.9")
      expect(block).not_to include("Motor:")
      expect(block).not_to include("Raiz de arquivos:")
    end

    it "keeps the engine fleet out of the public facts endpoint too" do
      # `GET /v1/chat/world` serves BentoWorld.facts merged with the tool manifest.
      # That is the same block rendered as JSON, so it is the same leak with a
      # different caller -- and it is the shape a guest is most likely to read.
      payload = Tenancy.with_business(stranger) do
        described_class.facts.merge("manifest" => BentoTool.manifest)
      end

      expect(payload["machine"]).to be_blank
      expect(payload["engine_url"]).to be_blank
      expect(payload["primary_model"]).to be_blank
      expect(payload["spares"]).to be_blank
      expect(payload["root"]).to be_blank
      expect(payload.to_json).not_to include("10.0.0.9")
      expect(payload.to_json).not_to include("3087")
    end

    # The direction that matters just as much. Refusing HER is not refusing
    # everything: a stranger still needs to know what day it is, which house it
    # speaks for and that it has a handful of files. Blanking the whole hash
    # would pass every test above and cost the non-Bento profile its usable
    # context -- which is how a containment fix turns into a denial of service.
    it "still gets its own house, the date and the file count" do
      facts = Tenancy.with_business(stranger) { described_class.facts(mode: "fast") }

      expect(facts["business"]).to eq(stranger.name)
      expect(facts["business_short_id"]).to eq(stranger.id.to_s[0, 8])
      expect(facts["date"]).to match(%r{\A\d{2}/\d{2}/\d{4}\z})
      expect(described_class::WEEKDAYS).to include(facts["weekday"])
      expect(facts["mode"]).to eq("fast")
      expect(facts["files_count"]).to eq(0)
      expect(facts["stt"]).to match(/\A(on|off)\z/)
      expect(facts["tts"]).to match(/\A(on|off)\z/)
    end

    # And the containment must not be one-directional: Bento keeps all of it. Her
    # "onde estou" is the whole point of this block, so a fix that blanksed the
    # facts for everyone would satisfy the leak specs and break her.
    it "leaves Bento's own topology completely intact" do
      facts = Tenancy.with_business(business) { described_class.facts(mode: "fast") }
      line = Tenancy.with_business(business) { described_class.line(mode: "fast") }

      expect(facts["machine"]).to be_present
      expect(facts["lan_host"]).to eq("10.0.0.9")
      expect(facts["terminal_port"]).to eq("3087")
      expect(facts["terminal_url"]).to eq("http://10.0.0.9:3087")
      expect(facts["engine_url"]).to eq(ENV.fetch("LM_STUDIO_URL", LmStudio::DEFAULT_URL))
      expect(facts["primary_model"]).to eq(ENV.fetch("BENTO_ENGINE_MODEL", LmStudio::DEFAULT_MODEL))
      expect(facts["spares"]).to be_present
      expect(facts["root"]).to eq(BentoRuntimeDir.root.to_s)
      expect(facts["self_notes"]).to eq(BentoSelfNotes.path.to_s)
      expect(line).to include("Máquina:")
      expect(line).to include("10.0.0.9:3087")
      expect(line).to include("Motor:")
      expect(line).to include("Raiz de arquivos:")
    end
  end
end
