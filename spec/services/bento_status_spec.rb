require "rails_helper"
require "net/http"
require "tmpdir"

RSpec.describe BentoStatus do
  let(:business) { create(:business) }

  before do
    described_class.reset_probes!
    # CHANGED 2026-09-30, with the topology containment fix. This file's examples
    # run against an ordinary tenant while asserting that the tenant's status line
    # carries `upstream 3/3`, `! fora <model>` and the absolute self-notes path.
    # So the leak was the contract, written down and green -- the same finding as
    # in BentoWorld, in the file that made leak 3 look complete.
    #
    # The business is now resolved as Bento's own, which is the only profile
    # entitled to those fields. The stranger's side lives in the containment
    # describe at the bottom, which re-stubs this to point elsewhere. Fixing the
    # gate without fixing this would have meant deleting seven assertions, and
    # that hides which side broke.
    allow(BentoProfile).to receive(:bento_business_id).and_return(business.id)
  end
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

    # The label has to carry the epistemic difference, or the distinction is
    # invisible exactly where it was needed. A confirmed outage and a host we
    # could not ask about are not the same sentence, and only one of them is
    # something she may act on.
    it "labels a host the prober said no to as out, not as unasked" do
      allow(SpeechToText::Registry).to receive(:enabled?).and_return(true)
      described_class.reset_probes!
      status = described_class.new(prober: ->(_h) { false })

      line = Tenancy.with_business(business) { status.line }

      expect(line).to include("! fora")
      expect(line).not_to include("? sem resposta")
    end

    it "labels a host we never got an answer from as unasked rather than out" do
      allow(SpeechToText::Registry).to receive(:enabled?).and_return(true)
      described_class.reset_probes!
      # A prober that never finishes is our failure, not a verdict on the host.
      status = described_class.new(prober: ->(_h) { sleep(BentoStatus::PROBE_TIMEOUT + 5); true })

      line = Tenancy.with_business(business) { status.line }

      expect(line).to include("? sem resposta")
      expect(line).not_to include("! fora")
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

    # ============================================================ CONTAINMENT
    # THE FOURTH LEAK, and the one that made leak 3 look finished.
    #
    # BentoWorld was gated, and then this was still open behind it. `BentoStatus`
    # reads the same host topology from the same process and hands it to every
    # profile through three doors at once:
    #
    #   1. `GET /v1/chat/status` -- `BentoStatus.summary`
    #   2. `@tool:status`        -- `JSON.pretty_generate(BentoStatus.summary)`
    #   3. THE PROMPT ITSELF    -- `BentoStatus.line` is appended as the runtime
    #                               status block on every single request
    #
    # So closing BentoWorld did not close the leak; it closed one of three ways
    # in. A stranger's prompt still carried `upstream 3/3`, `! fora
    # qwen3.8-9b-heretic-uncensored-nvfp4`, and the absolute path of the shared
    # self-notes directory in `self_notes.path`.
    #
    # The lesson is the one worth keeping: **a fix scoped to the class someone
    # pointed at is a guess about where the leak is.** The real unit is the fact,
    # not the file. Host topology is a fact of the house and reaches a stranger
    # by whatever path is still open.
    describe "containment: topology given to a non-Bento profile" do
      let(:stranger) { create(:business) }

      before do
        # Writable, and therefore still not Bento.
        path = BentoProfile.dir(stranger.id).join(BentoProfile::MANIFEST)
        path.dirname.mkpath
        path.write("name: stranger\nread_only: false\n", encoding: "UTF-8")
        allow(BentoProfile).to receive(:bento_business_id).and_return(business.id)
      end

      let(:status) { status_with({ "http://localhost:1234" => true, "http://192.168.0.85:1234" => false }) }

      # Door 1 and door 2 are the same payload. Asserted once, on `summary`.
      it "withholds the upstream chain, its hosts and its model names" do
        payload = Tenancy.with_business(stranger) { status.summary }

        expect(BentoProfile.for_business(stranger.id).read_only?).to be(false),
          "guard clause: writable, so this is the gate refusing, not read_only"

        expect(payload["upstream"]).to eq([])
        expect(payload["up"]).to be_blank
        expect(payload["missing"]).to eq([])
        expect(payload["unconfirmed"]).to eq([])
        expect(payload.to_json).not_to include("192.168.0.85")
        expect(payload.to_json).not_to include("192.168.0.245")
        expect(payload.to_json).not_to include("qwen3.8-9b-heretic-uncensored-nvfp4")
      end

      it "withholds the absolute self-notes path while keeping the count readable" do
        Tenancy.with_business(stranger) do
          create(:bento_message, business: stranger, role: "user", user_id: nil,
                                 content: "aguardando…", generation_status: "queued")
        end

        payload = Tenancy.with_business(stranger) { status.summary }

        # The path is a filesystem location on this host -- topology. The count is
        # a fact about the stranger's OWN notes, which is the one thing in this
        # payload they are entitled to, and it is what the status line exists to
        # surface. Blank the location, keep the measurement.
        expect(payload.dig("self_notes", "path")).to be_blank
        expect(payload.dig("self_notes", "path").to_s).not_to include("self-notes")
        expect(payload.dig("self_notes", "count")).to be_a(Integer)
        expect(payload["build"]).to eq(BentoBuild::SHA)
        expect(payload["business"]).to eq(stranger.name)
        expect(payload["pending"]).to eq(1)
        expect(payload["now"]).to be_present
      end

      # Door 3, and the one that actually reaches a prompt. `BentoStatus.line` is
      # appended as the runtime status block on every request, so this string is
      # not metadata a stranger could choose to ignore -- it is in their context.
      it "keeps the engine fleet and the notes path out of the prompt status line" do
        line = Tenancy.with_business(stranger) { status.line }

        expect(line).not_to include("upstream")
        expect(line).not_to include("! fora")
        expect(line).not_to include("qwen3.8-9b-heretic-uncensored-nvfp4")
        expect(line).not_to include("sem resposta")
      end

      # The other direction, which is the reason the leak specs above are not
      # enough on their own. Refusing the house's topology is not refusing the
      # status line: a stranger still needs to know what is running, what is
      # queued, and whether speech is on. Blanking `line` entirely would pass
      # every leak assertion here and leave a non-Bento profile with a status bar
      # that cannot describe its own state.
      it "still reports build, queue and speech to a non-Bento profile" do
        stub_const("BentoBuild::SHA", "abc1234")
        allow(SpeechToText::Registry).to receive(:enabled?).and_return(true)
        Tenancy.with_business(stranger) do
          create(:bento_message, business: stranger, role: "user", user_id: nil,
                                 content: "aguardando…", generation_status: "queued")
        end

        line = Tenancy.with_business(stranger) { status.line }

        expect(line).to include("build abc1234")
        expect(line).to include("1 na fila")
        expect(line).to eq("── build abc1234 · 1 na fila")
      end

      # And Bento keeps the whole instrument panel. Her `upstream 3/3` and her
      # `! fora <model>` are the operational truth she reasons over; a fix that
      # silenced them for everyone would satisfy the leak specs and blind her.
      it "leaves Bento's own status line and payload completely intact" do
        stub_const("BentoBuild::SHA", "abc1234")
        allow(SpeechToText::Registry).to receive(:enabled?).and_return(true)

        payload = Tenancy.with_business(business) { status.summary }
        line = Tenancy.with_business(business) { status.line }

        expect(payload["up"]).to eq("2/3")
        expect(payload["upstream"]).to be_present
        expect(payload["missing"]).to eq([ "qwen3.8-9b-heretic-uncensored-nvfp4@http://192.168.0.85:1234" ])
        expect(payload.dig("self_notes", "path")).to include("self-notes")
        expect(line).to include("upstream 2/3")
        expect(line).to include("! fora qwen3.8-9b-heretic-uncensored-nvfp4")
      end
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
    #
    # CHANGED 2026-09-30. This used to expect the crashed host in "missing".
    # That was the old conflation: our prober exploding is a fact about us, and
    # listing it as a missing upstream tells Bento a spare is down on the
    # strength of our own bug. It is now "unknown", and the expectation below
    # is the point of (f) rather than a loosened assertion.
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
      expect(payload["missing"]).to be_empty
      expect(payload["unconfirmed"]).to eq([ "qwen3.8-9b-heretic-uncensored-nvfp4@#{doomed}" ])
      expect(seen).to match_array(targets - [ doomed ])
    end

    # The whole round gets ONE deadline, not one per host. The old per-thread
    # `join(PROBE_TIMEOUT + 1)` meant three hosts sleeping 1.4s each took 4.2s
    # to draw, quietly undoing the concurrency fix on the chat render path.
    it "gives the whole probe round one deadline, not one per host" do
      wait = BentoStatus::PROBE_TIMEOUT * 0.8
      status = described_class.new(prober: ->(_host) { sleep wait; true })

      elapsed = Tenancy.with_business(business) do
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        status.summary
        Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      end

      # 3 x wait would be 3.6s. One shared deadline caps it at PROBE_TIMEOUT.
      expect(elapsed).to be < BentoStatus::PROBE_TIMEOUT
    end

    # Single-flight, not a global lock. The failure this guards is specific:
    # if the cache mutex is held across the network round when N threads miss on
    # the same cold cache, N renders each wait for the N-1 in front of them and
    # the chat page stalls for N x one-timeout. These threads must share ONE
    # round and must not queue behind it.
    #
    # This calls the private #probes rather than #summary on purpose. #summary
    # reads the queue (an RLS-scoped query needing Current.business), and
    # Current is thread-isolated, so a thread spawned here would raise
    # Tenancy::TenantNotSetError and test the fixture instead of the cache. The
    # single-flight lives in #probes, which is the honest unit for it.
    it "collapses concurrent cold-cache renders into a single probe round" do
      calls = 0
      lock = Mutex.new
      prober = ->(_host) { lock.synchronize { calls += 1 }; sleep 0.2; true }
      results = Array.new(4)
      statuses = Array.new(4) { described_class.new(prober: prober) }

      threads = statuses.each_with_index.map do |status, i|
        Thread.new { results[i] = status.send(:probes) }
      end
      threads.each(&:join)

      expect(results.map { |chain| chain.count { |t| t[:state] == "up" } }).to all(eq(3))
      # Three hosts, ONE round. A global lock would give 12: each thread
      # re-probed after waiting its turn.
      expect(calls).to eq(3)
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

  # (f) Bento asked, in her own words, for the difference between "it is down"
  # and "I could not find out". #reachable? cannot express that: it is a
  # boolean, and it answers false for a refusal AND for a silence. Those are
  # different claims about the world, and the bar she reads at prompt time used
  # to make the second one while wearing the first one's clothes.
  #
  # A refused connection is a statement BY the host: nothing is listening, and
  # the kernel is certain. A timeout is the absence of a statement, and the
  # reason for the absence could be the host, the switch, the DNS, or us being
  # slow. Reporting the second as the first is a confident answer we did not
  # earn, which is the exact failure mode this whole class of work is about.
  describe "#probe" do
    # Two shapes, because Net::HTTP can fail in two ways: by returning a
    # non-success response, and by raising. `and_return` with a lambda would
    # hand the lambda BACK as the response instead of calling it, which tests
    # nothing, so the raising cases go through and_raise.
    def http_stub(response)
      http = instance_double(Net::HTTP)
      allow(Net::HTTP).to receive(:new).and_return(http)
      allow(http).to receive(:open_timeout=)
      allow(http).to receive(:read_timeout=)
      allow(http).to receive(:request).and_return(response)
      http
    end

    def raising_http_stub(error)
      http = instance_double(Net::HTTP)
      allow(Net::HTTP).to receive(:new).and_return(http)
      allow(http).to receive(:open_timeout=)
      allow(http).to receive(:read_timeout=)
      allow(http).to receive(:request).and_raise(error)
      http
    end

    it "confirms a host that serves /v1/models" do
      http_stub(Net::HTTPOK.new("1.1", "200", "OK"))

      probe = described_class.new.probe("http://localhost:1234")

      expect(probe[:state]).to eq("up")
      expect(probe[:reason]).to be_nil
    end

    it "confirms down when the host answers with a non-success status" do
      http_stub(Net::HTTPBadGateway.new("1.1", "502", "Bad Gateway"))

      probe = described_class.new.probe("http://localhost:1234")

      expect(probe[:state]).to eq("down")
      expect(probe[:reason]).to be_present
    end

    it "confirms down when the connection is refused" do
      raising_http_stub(Errno::ECONNREFUSED)

      probe = described_class.new.probe("http://localhost:1234")

      expect(probe[:state]).to eq("down")
      expect(probe[:reason]).to match(/recusad|ECONNREFUSED/i)
    end

    # The one that matters. A silence is not a verdict.
    it "says unknown, not down, when the host simply never answered" do
      raising_http_stub(Net::ReadTimeout)

      probe = described_class.new.probe("http://localhost:1234")

      expect(probe[:state]).to eq("unknown")
      expect(probe[:reason]).to be_present
    end

    it "says unknown on an unresolvable name rather than blaming the host" do
      raising_http_stub(SocketError.new("getaddrinfo: no such host"))

      probe = described_class.new.probe("http://mi50.invalid:1234")

      expect(probe[:state]).to eq("unknown")
    end

    it "degrades to unknown on an unexpected error instead of raising at her" do
      raising_http_stub(RuntimeError.new("something nobody planned for"))

      probe = described_class.new.probe("http://localhost:1234")

      expect(probe[:state]).to eq("unknown")
    end

    it "keeps reachable? as the boolean the existing callers depend on" do
      http_stub(Net::HTTPOK.new("1.1", "200", "OK"))
      expect(described_class.new.reachable?("http://localhost:1234")).to be(true)

      raising_http_stub(Net::ReadTimeout)
      expect(described_class.new.reachable?("http://localhost:1234")).to be(false)
    end
  end
end
