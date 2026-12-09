require "rails_helper"
require Rails.root.join("lib/lm_studio/fallback_client")

RSpec.describe LmStudio::SpareHealth do
  # A clock the spec drives by hand, so TTL behaviour is tested without sleeping.
  let(:clock) { [ 1_000.0 ] }
  let(:health) { described_class.new(now: -> { clock.first }) }

  def with_stubbed_probe(health, url, result)
    allow(health).to receive(:system_call_probe).with(url).and_return(result)
    health.status_for(url)
  end

  # Makes a probe behave like a box that answers, but only after burning `seconds`
  # of the injected clock. Drives the elapsed-time verdict without sleeping.
  def slow_probe(health, seconds:)
    allow(health).to receive(:system_call_probe) do
      clock[0] += seconds
      true
    end
  end

  describe "#status_for" do
    it "reports :unreachable when nothing answers on the port" do
      expect(with_stubbed_probe(health, "http://192.168.0.85:1234", false)).to eq(:unreachable)
    end

    it "reports :healthy when the box answers promptly" do
      expect(with_stubbed_probe(health, "http://192.168.0.245:1234", true)).to eq(:healthy)
    end

    it "reports :unknown for a blank url rather than guessing" do
      expect(health.status_for("")).to eq(:unknown)
      expect(health.status_for(nil)).to eq(:unknown)
    end

    it "returns :unknown when a probe has no verdict to give" do
      allow(health).to receive(:system_call_probe).and_return(:indeterminate)
      allow(health).to receive(:probe).and_return({ status: :unknown, at: clock.first })

      expect(health.status_for("http://192.168.0.245:1234")).to eq(:unknown)
    end

    # The distinguishing case from the 2026-10-01 outage: .245 answered probes
    # fine but was too cold to answer inside the caller's budget. Collapsing these
    # two verdicts into one boolean is what let a 235s cold load look healthy.
    it "reports :degraded for a reachable box that is far too slow to answer" do
      slow_probe(health, seconds: 5.0)

      expect(health.status_for("http://192.168.0.245:1234")).to eq(:degraded)
    end

    it "treats a probe slower than the slow threshold as degraded, not healthy" do
      slow_probe(health, seconds: described_class::SLOW_PROBE_SECONDS + 0.01)

      expect(health.status_for("http://192.168.0.245:1234")).to eq(:degraded)
    end

    it "treats a probe at exactly the slow threshold as healthy" do
      slow_probe(health, seconds: described_class::SLOW_PROBE_SECONDS)

      expect(health.status_for("http://192.168.0.245:1234")).to eq(:healthy)
    end

    it "caches a verdict inside the TTL instead of re-probing on every message" do
      expect(health).to receive(:system_call_probe).once.and_return(false)

      3.times { health.status_for("http://192.168.0.85:1234") }
    end

    it "re-probes once the TTL has expired, so a flapping box comes back on its own" do
      expect(health).to receive(:system_call_probe).twice.and_return(false, true)

      expect(health.status_for("http://192.168.0.85:1234")).to eq(:unreachable)
      clock[0] += described_class::TTL + 1
      expect(health.status_for("http://192.168.0.85:1234")).to eq(:healthy)
    end

    it "does not re-probe before the TTL has elapsed" do
      expect(health).to receive(:system_call_probe).once.and_return(false)

      health.status_for("http://192.168.0.85:1234")
      clock[0] += described_class::TTL - 1
      health.status_for("http://192.168.0.85:1234")
    end
  end

  describe "#usable?" do
    it "is true only for a healthy spare" do
      allow(health).to receive(:status_for).with("http://a:1234").and_return(:healthy)
      allow(health).to receive(:status_for).with("http://b:1234").and_return(:unreachable)
      allow(health).to receive(:status_for).with("http://c:1234").and_return(:degraded)
      allow(health).to receive(:status_for).with("http://d:1234").and_return(:unknown)

      expect(health.usable?("http://a:1234")).to be(true)
      expect(health.usable?("http://b:1234")).to be(false)
      expect(health.usable?("http://c:1234")).to be(false)
      expect(health.usable?("http://d:1234")).to be(false)
    end
  end

  describe "trusting a real request over a probe" do
    it "marks a spare healthy after a real request succeeded despite a failed probe" do
      allow(health).to receive(:system_call_probe).and_return(false)
      expect(health.status_for("http://192.168.0.245:1234")).to eq(:unreachable)

      health.record_success("http://192.168.0.245:1234")

      expect(health.usable?("http://192.168.0.245:1234")).to be(true)
    end

    it "marks a spare unreachable immediately after a real request failed" do
      allow(health).to receive(:system_call_probe).and_return(true)
      expect(health.status_for("http://192.168.0.85:1234")).to eq(:healthy)

      health.record_failure("http://192.168.0.85:1234", 502)

      expect(health.usable?("http://192.168.0.85:1234")).to be(false)
    end

    it "does not re-probe a spare that just proved itself in a real request" do
      expect(health).not_to receive(:system_call_probe)

      health.record_success("http://192.168.0.245:1234")

      expect(health.usable?("http://192.168.0.245:1234")).to be(true)
    end

    it "keeps verdict bookkeeping per url rather than globally" do
      health.record_success("http://192.168.0.245:1234")
      health.record_failure("http://192.168.0.85:1234")

      expect(health.usable?("http://192.168.0.245:1234")).to be(true)
      expect(health.usable?("http://192.168.0.85:1234")).to be(false)
    end
  end

  describe "#reset!" do
    it "forgets every verdict so a fresh probe runs" do
      allow(health).to receive(:system_call_probe).and_return(false)
      health.status_for("http://192.168.0.85:1234")

      health.reset!

      expect(health).to receive(:system_call_probe).and_return(true)
      expect(health.status_for("http://192.168.0.85:1234")).to eq(:healthy)
    end
  end

  describe "#system_call_probe" do
    it "is false for a url it cannot parse" do
      expect(health.send(:system_call_probe, "not a url")).to be(false)
    end

    it "is false for a url with no port to connect to" do
      expect(health.send(:system_call_probe, "http://")).to be(false)
    end

    it "refuses to hang on an unroutable host, honoring the probe budget" do
      allow(Socket).to receive(:tcp).and_raise(SocketError.new("No route to host"))

      expect(health.send(:system_call_probe, "http://192.168.0.85:1234")).to be(false)
    end
  end
end

RSpec.describe LmStudio::FallbackClient, "spare health routing" do
  let(:text_payload) do
    { "model" => "bento-mvp", "messages" => [ { "role" => "user", "content" => "honey?" } ] }
  end

  let(:clock) { [ 1_000.0 ] }
  let(:health) { LmStudio::SpareHealth.new(now: -> { clock.first }) }

  def stub_client(status:)
    LmStudio::MockClient.new(status: status, reply: { "ok" => true })
  end

  def build(primary:, spares:, health:)
    described_class.new(primary: primary, spares: spares, health: health)
  end

  # The 2026-10-01 outage, reproduced: .172 busy, .85 has no route to host.
  # Before health routing, every message paid for the dead box; now it is skipped.
  it "skips a spare known to be unreachable instead of spending a request on it" do
    dead = stub_client(status: 502)
    healthy = stub_client(status: 200)
    health = LmStudio::SpareHealth.new
    allow(health).to receive(:usable?).with("http://192.168.0.85:1234").and_return(false)
    allow(health).to receive(:usable?).with("http://192.168.0.245:1234").and_return(true)

    client = build(
      primary: stub_client(status: 502),
      spares: [
        { model: "nvfp4", url: "http://192.168.0.85:1234", client: dead },
        { model: "distill", url: "http://192.168.0.245:1234", client: healthy }
      ],
      health: health
    )

    reply = client.chat(text_payload)

    expect(reply.status).to eq(200)
    expect(dead.last_payload).to be_nil
    expect(healthy.last_payload["model"]).to eq("distill")
  end

  it "skips a reachable-but-too-slow spare, which is how a cold .245 loses a turn" do
    cold = stub_client(status: 502)
    warm = stub_client(status: 200)
    health = LmStudio::SpareHealth.new
    allow(health).to receive(:usable?).with("http://192.168.0.245:1234").and_return(false)
    allow(health).to receive(:usable?).with("http://192.168.0.85:1234").and_return(true)

    client = build(
      primary: stub_client(status: 502),
      spares: [
        { model: "distill", url: "http://192.168.0.245:1234", client: cold },
        { model: "nvfp4", url: "http://192.168.0.85:1234", client: warm }
      ],
      health: health
    )

    reply = client.chat(text_payload)

    expect(reply.status).to eq(200)
    expect(cold.last_payload).to be_nil
    expect(warm.last_payload["model"]).to eq("nvfp4")
  end

  it "still tries the spares when every one is judged unusable, so the turn is not lost" do
    first = stub_client(status: 200)
    client = build(
      primary: stub_client(status: 502),
      spares: [ { model: "a", url: "http://a:1234", client: first } ],
      health: instance_double(LmStudio::SpareHealth, usable?: false, record_success: nil, record_failure: nil)
    )

    reply = client.chat(text_payload)

    expect(reply.status).to eq(200)
    expect(first.last_payload["model"]).to eq("a")
  end

  it "keeps the configured order among the spares it does ask" do
    first = stub_client(status: 502)
    second = stub_client(status: 200)
    health = instance_double(LmStudio::SpareHealth, usable?: true, record_success: nil, record_failure: nil)

    client = build(
      primary: stub_client(status: 502),
      spares: [
        { model: "first", url: "http://a:1234", client: first },
        { model: "second", url: "http://b:1234", client: second }
      ],
      health: health
    )

    expect(client.chat(text_payload).status).to eq(200)
    expect(first.last_payload["model"]).to eq("first")
    expect(second.last_payload["model"]).to eq("second")
  end

  it "records a real success so the next message trusts the box without re-probing" do
    spare = stub_client(status: 200)
    health = LmStudio::SpareHealth.new

    client = build(
      primary: stub_client(status: 502),
      spares: [ { model: "distill", url: "http://192.168.0.245:1234", client: spare } ],
      health: health
    )

    client.chat(text_payload)

    expect(health.usable?("http://192.168.0.245:1234")).to be(true)
  end

  it "records a real failure so the next message skips the box that just failed" do
    spare = stub_client(status: 502)
    health = LmStudio::SpareHealth.new

    client = build(
      primary: stub_client(status: 502),
      spares: [ { model: "nvfp4", url: "http://192.168.0.85:1234", client: spare } ],
      health: health
    )

    client.chat(text_payload)

    expect(health.usable?("http://192.168.0.85:1234")).to be(false)
  end

  it "carries the url on every env-built spare so health can be keyed per box" do
    client = described_class.from_env

    expect(client.spares.map { |spare| spare[:url] }).to eq([
      "http://192.168.0.245:1234",
      "http://192.168.0.85:1234"
    ])
  end

  it "asks every spare when no health tracker is wired, behaving like the plain client" do
    first = stub_client(status: 502)
    second = stub_client(status: 200)
    client = described_class.new(
      primary: stub_client(status: 502),
      spares: [ { model: "first", client: first }, { model: "second", client: second } ]
    )

    expect(client.chat(text_payload).status).to eq(200)
    expect(first.last_payload).not_to be_nil
    expect(second.last_payload).not_to be_nil
  end

  # A box with no free slot is a box that is working. Recording 429/503 with the
  # same 60s exclusion as a host with no route made SpareHealth unable to describe
  # its own subject -- the header says a busy box "heals in seconds" while the
  # code gave it the full TTL and never read the status it stored.
  describe "busy versus broken" do
    it "excludes a busy box for only the short busy window" do
      health.record_failure("http://192.168.0.245:1234", 429)

      clock[0] += LmStudio::SpareHealth::BUSY_TTL + 0.01
      allow(health).to receive(:probe).and_return({ status: :healthy, at: clock.first })

      expect(health.status_for("http://192.168.0.245:1234")).to eq(:healthy)
    end

    it "still excludes a busy box inside the short busy window" do
      health.record_failure("http://192.168.0.245:1234", 503)

      clock[0] += LmStudio::SpareHealth::BUSY_TTL - 0.01

      expect(health.usable?("http://192.168.0.245:1234")).to be(false)
    end

    # The contrast that matters: a broken box must still be excluded when a busy
    # one would already have been readmitted. Advancing past the full TTL is what
    # distinguishes it -- at BUSY_TTL both look identical, which is the bug.
    it "excludes a genuinely broken box well past the busy window" do
      health.record_failure("http://192.168.0.85:1234", 502)
      allow(health).to receive(:probe).and_return({ status: :healthy, at: clock.first })

      clock[0] += LmStudio::SpareHealth::BUSY_TTL + 0.01
      expect(health.status_for("http://192.168.0.85:1234")).to eq(:unreachable)

      clock[0] += LmStudio::SpareHealth::TTL
      expect(health.status_for("http://192.168.0.85:1234")).to eq(:healthy)
    end

    it "excludes a box with no route for the full ttl" do
      health.record_failure("http://192.168.0.85:1234", nil)
      allow(health).to receive(:probe).and_return({ status: :unreachable, at: clock.first })

      clock[0] += LmStudio::SpareHealth::BUSY_TTL + 0.01

      expect(health.status_for("http://192.168.0.85:1234")).to eq(:unreachable)
    end

    it "keeps the recorded status available instead of writing it and never reading it" do
      health.record_failure("http://192.168.0.245:1234", 429)
      clock[0] += LmStudio::SpareHealth::BUSY_TTL + 0.01
      allow(health).to receive(:probe).and_return({ status: :healthy, at: clock.first })
      health.status_for("http://192.168.0.245:1234")

      health.record_failure("http://192.168.0.245:1234", 429)
      verdict = health.instance_variable_get(:@verdicts)["http://192.168.0.245:1234"]

      expect(verdict[:failed_status]).to eq(429)
      expect(verdict[:busy]).to be(true)
    end
  end

  # BentoPromptJob retries 429/502/503 and gives up on anything else. The chain
  # used to return the LAST spare's failure whatever it was, so a primary 503
  # (busy, retryable) plus one spare 400 (model not loaded, not retryable) reached
  # the job as a 400 -- and the job marked the message failed instead of retrying.
  # A spare's error must never cancel a retry the primary already earned.
  describe "which failure reaches the caller" do
    it "returns a spare's success" do
      client = build(
        primary: stub_client(status: 502),
        spares: [ { model: "distill", url: "http://192.168.0.245:1234", client: stub_client(status: 200) } ],
        health: health
      )

      expect(client.chat(text_payload).status).to eq(200)
    end

    it "keeps the primary's retryable error when a spare fails non-retryably" do
      client = build(
        primary: stub_client(status: 503),
        spares: [ { model: "distill", url: "http://192.168.0.245:1234", client: stub_client(status: 400) } ],
        health: health
      )

      expect(client.chat(text_payload).status).to eq(503)
    end

    # A spare with no HTTP verdict at all sits in the same tier as 503 -- both are
    # worth retrying -- so the newest wins. What matters is that the caller still
    # gets something it may retry: the job reads nil as retryable, so either way
    # the turn is raised and retried. What must never happen is a nil status
    # arriving where a retryable one used to be, so this pins the tier rather
    # than the exact status.
    it "still hands the caller a retryable answer when a spare returns no status" do
      client = build(
        primary: stub_client(status: 503),
        spares: [ { model: "distill", url: "http://192.168.0.245:1234", client: stub_client(status: nil) } ],
        health: health
      )

      expect(client.chat(text_payload).status).to be_nil.or eq(503)
    end

    # A non-retryable primary error is never even offered to the chain: `chat`
    # returns it as terminal without asking a spare. So a spare can only ever
    # supply a NON-retryable answer via fast mode, where the primary is skipped.
    it "keeps the newest answer when nothing in the chain was worth retrying" do
      client = build(
        primary: stub_client(status: 400),
        spares: [ { model: "distill", url: "http://192.168.0.245:1234", client: stub_client(status: 404) } ],
        health: health
      )

      reply = Current.set(chat_mode: "fast") { client.chat(text_payload) }

      expect(reply.status).to eq(404)
    end

    it "promotes the first retryable spare found after a non-retryable one" do
      client = build(
        primary: stub_client(status: 400),
        spares: [
          { model: "first", url: "http://192.168.0.245:1234", client: stub_client(status: 404) },
          { model: "second", url: "http://192.168.0.85:1234", client: stub_client(status: 503) }
        ],
        health: health
      )

      reply = Current.set(chat_mode: "fast") { client.chat(text_payload) }

      expect(reply.status).to eq(503)
    end

    it "keeps the newest answer when every spare fails at the same tier" do
      client = build(
        primary: stub_client(status: 503),
        spares: [
          { model: "first", url: "http://192.168.0.245:1234", client: stub_client(status: 502) },
          { model: "second", url: "http://192.168.0.85:1234", client: stub_client(status: 502) }
        ],
        health: health
      )

      expect(client.chat(text_payload).status).to eq(502)
    end

    it "does not let a later spare demote a retryable answer already in hand" do
      client = build(
        primary: stub_client(status: 503),
        spares: [
          { model: "first", url: "http://192.168.0.245:1234", client: stub_client(status: 400) },
          { model: "second", url: "http://192.168.0.85:1234", client: stub_client(status: 401) }
        ],
        health: health
      )

      expect(client.chat(text_payload).status).to eq(503)
    end

    it "reports the last and most specific non-retryable answer, with its body" do
      client = build(
        primary: stub_client(status: 400),
        spares: [ { model: "distill", url: "http://192.168.0.245:1234", client: stub_client(status: 404) } ],
        health: health
      )

      reply = Current.set(chat_mode: "fast") { client.chat(text_payload) }

      expect(reply.status).to eq(404)
      expect(reply.body).to eq("ok" => true)
    end

    it "leaves a non-retryable primary error alone when no spare is reachable" do
      client = build(
        primary: stub_client(status: 401),
        spares: [ { model: "distill", url: "http://192.168.0.245:1234", client: stub_client(status: 200) } ],
        health: health
      )
      allow(client).to receive(:reachable_spares).and_return([])

      expect(client.chat(text_payload).status).to eq(401)
    end
  end
end
