require "rails_helper"

# The loopback client for the host-side music daemon.
#
# Every example drives the real request-building and error-mapping code through
# the `transport:` seam. Nothing here stubs `request`, so the parts that actually
# break in production stay covered: the loopback guard, the status dispatch, and
# the filename rules.
RSpec.describe BentoTool::MusicPlayer do
  # Real Net::HTTP response subclasses -- MusicPlayer dispatches with
  # `case response when Net::HTTPSuccess`, so a double would take the unknown
  # branch for every status.
  def json_response(code, body)
    klass = Net::HTTPResponse::CODE_TO_OBJ.fetch(code.to_s)
    response = klass.new("1.1", code.to_s, "stubbed")
    response.instance_variable_set(:@body, body.nil? ? nil : JSON.generate(body))
    response.instance_variable_set(:@read, true)
    response
  end

  # Records every request the client builds, so a spec can assert the shape
  # (method, path, headers, body) instead of just the parsed answer.
  def recorder(responses)
    seen = []
    transport = lambda do |request|
      seen << request
      result = responses.call(request)
      raise result if result.is_a?(Exception)
      result
    end
    [ transport, seen ]
  end

  # A response whose body is NOT JSON, which is the case the client's rescue
  # branch exists for.
  def raw_response(code, body)
    klass = Net::HTTPResponse::CODE_TO_OBJ.fetch(code.to_s)
    response = klass.new("1.1", code.to_s, "stubbed")
    response.instance_variable_set(:@body, body)
    response.instance_variable_set(:@read, true)
    response
  end

  def player(responses, **options)
    transport, seen = recorder(responses)
    [ described_class.new(transport: transport, **options), seen ]
  end

  describe "liveness" do
    it "reports available when the daemon answers ok" do
      subject, seen = player(->(_r) { json_response(200, { "ok" => true, "player" => nil }) })

      expect(subject.available?).to be(true)
      expect(subject.health).to eq("ok" => true, "player" => nil)
      expect(seen.map { |r| [ r.method, r.path ] }).to eq([ [ "GET", "/health" ], [ "GET", "/health" ] ])
    end

    # `available?` swallows PlayerUnavailable on purpose: the question it answers
    # is "is it there?", and an unreachable daemon is simply not there.
    it "reports unavailable rather than raising when the daemon is not listening" do
      subject, = player(->(_r) { Errno::ECONNREFUSED.new })

      expect(subject.available?).to be(false)
    end

    it "reports unavailable when the daemon says it is not ok" do
      subject, = player(->(_r) { json_response(200, { "ok" => false }) })

      expect(subject.available?).to be(false)
    end
  end

  describe "now_playing" do
    it "reports the basename of what is playing" do
      subject, = player(->(_r) { json_response(200, { "ok" => true, "player" => { "running" => true, "path" => "/music/bento/rosa.mp3" } }) })

      expect(subject.now_playing).to eq("rosa")
    end

    it "reports nothing when nothing is playing" do
      subject, = player(->(_r) { json_response(200, { "ok" => true, "player" => { "running" => false } }) })

      expect(subject.now_playing).to be_nil
    end

    it "reports nothing when the daemon has no player state at all" do
      subject, = player(->(_r) { json_response(200, { "ok" => true }) })

      expect(subject.now_playing).to be_nil
    end

    it "reports nothing rather than raising when the daemon is unreachable" do
      subject, = player(->(_r) { Errno::ECONNREFUSED.new })

      expect(subject.now_playing).to be_nil
    end
  end

  describe "#list" do
    it "returns the daemon's own listing" do
      subject, seen = player(->(_r) { json_response(200, { "tracks" => %w[a.mp3 b.flac] }) })

      expect(subject.list).to eq(%w[a.mp3 b.flac])
      expect(seen.last.path).to eq("/list")
    end

    it "escapes a filter into the query string" do
      subject, seen = player(->(_r) { json_response(200, { "tracks" => [] }) })

      subject.list("rosa & alice")

      expect(seen.last.path).to eq("/list?filter=rosa+%26+alice")
    end

    it "omits the query entirely for a blank filter" do
      subject, seen = player(->(_r) { json_response(200, { "tracks" => [] }) })

      subject.list("")

      expect(seen.last.path).to eq("/list")
    end

    # A daemon that answers with something unparseable is not a reason to raise
    # mid-conversation; an empty list is the safe reading.
    it "treats an unparseable body as an empty listing" do
      subject, = player(->(_r) { raw_response(200, "<html>daemon down</html>") })

      expect(subject.list).to eq([])
    end
  end

  describe "#play" do
    it "posts the validated track name as JSON" do
      subject, seen = player(->(_r) { json_response(200, { "track" => "rosa.mp3" }) })

      expect(subject.play("rosa.mp3")).to eq("track" => "rosa.mp3")
      request = seen.last
      expect([ request.method, request.path ]).to eq([ "POST", "/play" ])
      expect(request["Content-Type"]).to eq("application/json")
      expect(JSON.parse(request.body)).to eq("track" => "rosa.mp3")
    end

    it "strips surrounding whitespace from the name" do
      subject, seen = player(->(_r) { json_response(200, { "track" => "rosa.mp3" }) })

      subject.play("  rosa.mp3  ")

      expect(JSON.parse(seen.last.body)).to eq("track" => "rosa.mp3")
    end

    # A daemon 404 means the name did not survive ITS check, so this is a Rejected
    # (the caller's fault) rather than PlayerUnavailable (the daemon's).
    it "raises Rejected with the daemon's own message on a 404" do
      subject, = player(->(_r) { json_response(404, { "error" => "não encontrei essa faixa" }) })

      expect { subject.play("rosa.mp3") }
        .to raise_error(described_class::Rejected, "não encontrei essa faixa")
    end

    it "raises Rejected with a default message when a 404 carries no error" do
      subject, = player(->(_r) { json_response(404, {}) })

      expect { subject.play("rosa.mp3") }.to raise_error(described_class::Rejected, "não encontrado")
    end

    # Any other status is the daemon's problem, not the caller's, and must not be
    # reported as a bad filename.
    it "raises PlayerUnavailable for a 500" do
      subject, = player(->(_r) { json_response(500, {}) })

      expect { subject.play("rosa.mp3") }.to raise_error(described_class::PlayerUnavailable, "HTTP 500")
    end

    it "raises PlayerUnavailable for a 503" do
      subject, = player(->(_r) { json_response(503, {}) })

      expect { subject.play("rosa.mp3") }.to raise_error(described_class::PlayerUnavailable, "HTTP 503")
    end
  end

  describe "#stop" do
    it "deletes the play resource" do
      subject, seen = player(->(_r) { json_response(200, { "stopped" => true }) })

      expect(subject.stop).to eq("stopped" => true)
      expect([ seen.last.method, seen.last.path ]).to eq([ "DELETE", "/play" ])
    end

    # stop takes no argument on purpose, so there is nothing to validate and
    # nothing that could name a process.
    it "cannot be aimed at anything, because it accepts no argument" do
      expect(described_class.instance_method(:stop).arity).to eq(0)
    end
  end

  describe "the loopback guard" do
    # The daemon is bound to 127.0.0.1. Configuration alone must never be able to
    # point this client at a network address.
    it "refuses a non-loopback host" do
      subject, seen = player(->(_r) { json_response(200, {}) }, url: "http://10.0.0.5:8140")

      expect { subject.health }.to raise_error(described_class::PlayerUnavailable, "só local")
      expect(seen).to be_empty
    end

    it "allows 127.0.0.1" do
      subject, = player(->(_r) { json_response(200, { "ok" => true }) }, url: "http://127.0.0.1:8140")

      expect(subject.available?).to be(true)
    end

    it "allows localhost" do
      subject, = player(->(_r) { json_response(200, { "ok" => true }) }, url: "http://localhost:8140")

      expect(subject.available?).to be(true)
    end
  end

  describe "transport failures" do
    # These are the failures that actually happened on the night Bento could not
    # be reached: the daemon simply was not there. Each must become
    # PlayerUnavailable, never a raw Errno escaping into a job.
    {
      "a refused connection" => Errno::ECONNREFUSED.new,
      "an unreachable host" => Errno::EHOSTUNREACH.new,
      "an open timeout" => Net::OpenTimeout.new,
      "a read timeout" => Net::ReadTimeout.new,
      "a socket error" => SocketError.new,
      "an IO error" => IOError.new
    }.each do |description, error|
      it "turns #{description} into PlayerUnavailable" do
        subject, = player(->(_r) { error })

        expect { subject.health }.to raise_error(described_class::PlayerUnavailable, "o leitor não respondeu")
      end
    end
  end

  describe "#validate_name" do
    subject { described_class.new(transport: ->(_r) { json_response(200, {}) }) }

    it "accepts every audio extension it claims to support" do
      %w[a.mp3 a.flac a.m4a a.ogg a.opus a.wav a.aac a.wma a.aiff a.ape].each do |name|
        expect(subject.validate_name(name)).to eq(name)
      end
    end

    it "is case-insensitive about the extension" do
      expect(subject.validate_name("ROSA.MP3")).to eq("ROSA.MP3")
    end

    # The rule that matters: a bare filename, never a path. Checked here so that
    # weakening this check still leaves the daemon's own check as a backstop.
    {
      "a forward slash" => "a/b.mp3",
      "a backslash" => "a\\b.mp3",
      "a bare dot-dot" => "..",
      "a leading dot" => ".hidden.mp3",
      "an absolute path" => "/etc/passwd",
      "a parent traversal" => "../secrets.mp3"
    }.each do |description, bad|
      it "refuses #{description}" do
        expect { subject.validate_name(bad) }.to raise_error(described_class::Rejected, "usa só o nome do ficheiro")
      end
    end

    it "refuses an empty name" do
      expect { subject.validate_name("   ") }.to raise_error(described_class::Rejected, "usa só o nome do ficheiro")
    end

    it "refuses nil" do
      expect { subject.validate_name(nil) }.to raise_error(described_class::Rejected)
    end

    it "refuses a name over the length limit" do
      long = "#{'a' * described_class::MAX_NAME_CHARS}.mp3"

      expect { subject.validate_name(long) }
        .to raise_error(described_class::Rejected, "nome demasiado longo")
    end

    it "refuses something that is not audio at all" do
      expect { subject.validate_name("notes.txt") }.to raise_error(described_class::Rejected, "não parece áudio")
    end

    it "refuses a name with no extension" do
      expect { subject.validate_name("rosa") }.to raise_error(described_class::Rejected, "não parece áudio")
    end
  end
end
