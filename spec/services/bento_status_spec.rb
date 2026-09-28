require "rails_helper"
require "net/http"
require "tmpdir"

RSpec.describe BentoStatus do
  let(:business) { create(:business) }

  before { described_class.reset_probes! }
  after { described_class.reset_probes! }

  # Pin the spare chain to its default (primary + 2 spares) so probe targets
  # are deterministic regardless of what the CI environment injects.
  around do |example|
    previous = ENV["BENTO_FALLBACK_MODELS"]
    ENV["BENTO_FALLBACK_MODELS"] = LmStudio::FallbackClient::DEFAULT_FALLBACK_MODELS
    example.run
  ensure
    previous.nil? ? ENV.delete("BENTO_FALLBACK_MODELS") : ENV["BENTO_FALLBACK_MODELS"] = previous
  end

  def prober_for(results)
    ->(host) { results.fetch(host, true) }
  end

  def status_with(results = {})
    described_class.new(prober: prober_for(results))
  end

  def status_targets
    described_class.new(prober: ->(_h) { true })
                   .send(:probe_targets).map { |t| t[:host] }
  end

  describe "#line" do
    it "reports build, upstream reachability and an idle terminal without off-markers" do
      stub_const("BentoBuild::SHA", "abc1234")
      allow(SpeechToText::Registry).to receive(:enabled?).and_return(true)
      status = status_with({ "http://localhost:1234" => true })

      line = Tenancy.with_business(business) { status.line }

      expect(line).to eq("── build abc1234 · upstream 3/3 · ocioso")
    end

    it "lists the queue when prompts are pending" do
      allow(SpeechToText::Registry).to receive(:enabled?).and_return(true)
      Tenancy.with_business(business) do
        create(:bento_message, business: business, role: "user", user_id: nil,
                               content: "aguardando…", generation_status: "queued")
      end
      status = status_with({ "http://localhost:1234" => true })

      line = Tenancy.with_business(business) { status.line }

      expect(line).to include("1 na fila")
    end

    it "flags a missing spare on the line" do
      allow(SpeechToText::Registry).to receive(:enabled?).and_return(true)
      status = status_with({
        "http://localhost:1234" => true,
        "http://192.168.0.85:1234" => false
      })

      line = Tenancy.with_business(business) { status.line }

      expect(line).to include("upstream 2/3")
      expect(line).to include("! fora qwen3.8-9b-heretic-uncensored-nvfp4")
    end

    it "marks stt and tts as off when either feature is disabled" do
      allow(SpeechToText::Registry).to receive(:enabled?).and_return(false)
      muted = create(:business, settings: { "bento" => { "ui" => { "speech" => false } } })
      status = status_with({ "http://localhost:1234" => true })

      line = Tenancy.with_business(muted) { status.line }

      expect(line).to include("stt off")
      expect(line).to include("tts off")
    end
  end

  describe "#summary" do
    it "exposes machine-readable facts including reachability and missing hosts" do
      stub_const("BentoBuild::SHA", "abc1234")
      allow(SpeechToText::Registry).to receive(:enabled?).and_return(true)
      status = status_with({
        "http://localhost:1234" => true,
        "http://192.168.0.85:1234" => false
      })

      payload = Tenancy.with_business(business) { status.summary }

      expect(payload["build"]).to eq("abc1234")
      expect(payload["business"]).to eq(business.name)
      expect(payload["up"]).to eq("2/3")
      expect(payload["missing"]).to eq([ "qwen3.8-9b-heretic-uncensored-nvfp4@http://192.168.0.85:1234" ])
      expect(payload["stt"]).to be(true)
      expect(payload["tts"]).to be(true)
      expect(payload["now"]).to be_present
      hosts = payload["upstream"].then { |chain| chain.map { |t| t[:host] } }
      expect(payload["upstream"].map { |t| t[:host] }).to all(be_present)
      expect(hosts).to include("http://192.168.0.245:1234", "http://192.168.0.85:1234")
      expect(payload["upstream"].map { |t| t[:model] }).to include("primary")
    end

    it "caches probes within the TTL and re-probes on force" do
      calls = 0
      lock = Mutex.new
      prober = ->(host) { lock.synchronize { calls += 1 }; true }
      status = described_class.new(prober: prober)
      Tenancy.with_business(business) do
        status.summary
        status.summary
        expect(calls).to eq(3)
        status.summary(force: true)
        expect(calls).to eq(6)
      end
    end

    # REGRESSION 2026-07-28. The TTL used to be stored on the instance while
    # reset_probes! cleared a class ivar, and every entry point builds a
    # throwaway `new`. The example above passes anyway because it holds ONE
    # instance -- this one uses the real production path, a separate instance
    # per call, which is what silently re-probed on every single request.
    it "reuses the cache across separate instances, as the real entry points do" do
      calls = 0
      lock = Mutex.new
      prober = ->(_host) { lock.synchronize { calls += 1 }; true }

      Tenancy.with_business(business) do
        expect(described_class.new(prober: prober).summary["up"]).to eq("3/3")
        expect(described_class.new(prober: prober).summary["up"]).to eq("3/3")
        expect(calls).to eq(3)
        described_class.new(prober: prober).summary(force: true)
        expect(calls).to eq(6)
      end
    end

    # REGRESSION 2026-07-28. Thread#join re-raises whatever killed the thread, so
    # a prober that raised aborted the whole status render AND left the remaining
    # probes unjoined. The status line is on the chat render path; one bad host
    # must not take the page down.
    it "um prober que levanta não derruba os restantes nem a página" do
      # Discover the real targets rather than hardcoding hosts: the primary is
      # host.docker.internal:8000 in CI and localhost:1234 elsewhere.
      targets = status_targets
      doomed = targets.find { |h| h.include?(".85") } || targets.last
      seen = []
      lock = Mutex.new
      prober = lambda do |host|
        raise "probe exploded" if host == doomed
        lock.synchronize { seen << host }
        true
      end
      status = described_class.new(prober: prober)

      payload = Tenancy.with_business(business) { status.summary }

      expect(payload["up"]).to eq("2/3")
      expect(payload["missing"]).to eq([ "qwen3.8-9b-heretic-uncensored-nvfp4@#{doomed}" ])
      expect(seen).to match_array(targets - [ doomed ])
    end

    it "probes the whole chain concurrently instead of one host after another" do
      # A slow prober stands in for a dead host, where PROBE_TIMEOUT elapses.
      # Serially three hosts would cost three waits; concurrently, one.
      wait = BentoStatus::PROBE_TIMEOUT / 3.0
      status = described_class.new(prober: ->(_host) { sleep wait; true })

      elapsed = Tenancy.with_business(business) do
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        status.summary
        Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      end

      expect(elapsed).to be < ((3 * wait) * 0.6)
    end
  end

  describe "self-notes awareness" do
    around do |example|
      Dir.mktmpdir do |dir|
        ENV["BENTO_SELF_NOTES_PATH"] = File.join(dir, "bento-self.md")
        example.run
      ensure
        ENV.delete("BENTO_SELF_NOTES_PATH")
      end
    end

    it "exposes the top-layer fill and cap pressure in the summary and on the line" do
      stub_const("BentoBuild::SHA", "abc1234")
      allow(SpeechToText::Registry).to receive(:enabled?).and_return(true)
      File.write(ENV["BENTO_SELF_NOTES_PATH"],
                 "- um\n- [#{Date.today.strftime("%d/%m/%Y")}] a cidade de madrugada\n")
      status = status_with({ "http://localhost:1234" => true })

      payload = Tenancy.with_business(business) { status.summary }
      bytes = File.read(ENV["BENTO_SELF_NOTES_PATH"]).bytesize
      self_notes = payload["self_notes"]

      expect(self_notes["count"]).to eq(2)
      expect(self_notes["bytes"]).to eq(bytes)
      expect(self_notes["cap_bytes"]).to eq(BentoSelfNotes::MAX_FILE_LENGTH)
      expect(self_notes["usage_pct"]).to eq(((bytes.to_f / BentoSelfNotes::MAX_FILE_LENGTH) * 100).round(1))
      expect(self_notes["archive_bytes"]).to eq(0)
      expect(self_notes["archive_lines"]).to eq(0)

      line = Tenancy.with_business(business) { status.line }

      expect(line).to include("crenças 2 (")
      expect(line).to include("% do cap)")
    end
  end

  describe "#reachable?" do
    it "returns true when the host answers /v1/models" do
      http = instance_double(Net::HTTP)
      allow(Net::HTTP).to receive(:new).and_return(http)
      allow(http).to receive(:open_timeout=)
      allow(http).to receive(:read_timeout=)
      allow(http).to receive(:request).and_return(Net::HTTPOK.new("1.1", "200", "OK"))

      expect(described_class.new.reachable?("http://localhost:1234")).to be(true)
    end

    it "returns false on a non-success response" do
      http = instance_double(Net::HTTP)
      allow(Net::HTTP).to receive(:new).and_return(http)
      allow(http).to receive(:open_timeout=)
      allow(http).to receive(:read_timeout=)
      allow(http).to receive(:request).and_return(Net::HTTPBadGateway.new("1.1", "502", "Bad Gateway"))

      expect(described_class.new.reachable?("http://localhost:1234")).to be(false)
    end

    it "returns false when the host refuses the connection" do
      http = instance_double(Net::HTTP)
      allow(Net::HTTP).to receive(:new).and_return(http)
      allow(http).to receive(:open_timeout=)
      allow(http).to receive(:read_timeout=)
      allow(http).to receive(:request).and_raise(Errno::ECONNREFUSED)

      expect(described_class.new.reachable?("http://localhost:1234")).to be(false)
    end
  end
end
