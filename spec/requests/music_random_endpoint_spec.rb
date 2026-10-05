require "rails_helper"

# The console button that plays a random track for Pedro.
#
# The two existing examples in spec/requests/music_button_spec.rb assert the
# button is RENDERED on the console page. That is worth having and it is not the
# same thing as exercising the endpoint: rendering proves the control is on the
# page, pressing it proves what happens when Pedro presses it. Between them the
# controller went from 0% covered to fully covered, and the second one is where
# the interesting behaviour lives.
#
# The daemon is never contacted. MusicPlayer takes a `transport:` seam, so every
# example below feeds it a canned Net::HTTPResponse and the loopback request
# shape is asserted rather than mocked away.
RSpec.describe MusicRandomController, type: :request do
  let(:business) { create(:business) }
  let(:owner) { Tenancy.with_business(business) { create(:user, :owner, business: business) } }

  # A REAL Net::HTTPSuccess subclass, not a double. MusicPlayer dispatches on
  # `case response when Net::HTTPSuccess`, and an instance_double is not a kind of
  # Net::HTTPSuccess -- so a double makes every request look like an unknown
  # status and the client raises "HTTP 200". Building the real class is what lets
  # these specs exercise the dispatch the daemon's answers actually go through.
  def json_response(code, body)
    klass = Net::HTTPResponse::CODE_TO_OBJ.fetch(code.to_s)
    response = klass.new("1.1", code.to_s, "stubbed")
    response.instance_variable_set(:@body, JSON.generate(body))
    response.instance_variable_set(:@read, true)
    response
  end

  # Routes every daemon call by method and path, so a spec can state exactly what
  # the controller asked for and what it did with the answer.
  def stub_daemon(health:, list: [], play: nil, stop: nil)
    player = play || { "track" => "random.mp3" }
    stopped = stop || { "stopped" => true }
    calls = []

    transport = lambda do |request|
      path = request.path
      calls << [ request.method, path ]
      case [ request.method, path.split("?").first ]
      in [ "GET", "/health" ] then json_response(200, health)
      in [ "GET", "/list" ] then json_response(200, { "tracks" => list })
      in [ "POST", "/play" ] then json_response(200, player)
      in [ "DELETE", "/play" ] then json_response(200, stopped)
      else json_response(500, {})
      end
    end

    [ transport, calls ]
  end

  def with_player(transport)
    music_player = BentoTool::MusicPlayer.new(transport: transport)
    allow(BentoTool::MusicPlayer).to receive(:new).and_return(music_player)
    yield music_player
  end

  before do
    BentoTool.reset_music_player!
    allow(BentoTool).to receive(:writing?).with("music_play").and_return(true)
  end

  after { BentoTool.reset_music_player! }

  describe "authorization" do
    it "refuses a read_only session before it ever asks the daemon" do
      read_only = Tenancy.with_business(business) { create(:user, :owner, business: business, read_only: true) }
      login_as read_only, scope: :user
      transport, calls = stub_daemon(health: { "ok" => true, "player" => nil })

      with_player(transport) { post "/v1/chat/music/random" }

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq("error" => "sessão só de leitura")
      expect(calls).to be_empty
    end

    # music_play is a WRITER, so it needs the chat capability. The policy says
    # `true` to everyone today, so this pins the BRANCH rather than current
    # policy: if the policy is ever tightened, the button must refuse with it
    # instead of starting sound for a user the console would not have shown.
    it "refuses when the chat capability is denied" do
      login_as owner, scope: :user
      allow_any_instance_of(BentoChatPolicy).to receive(:show?).and_return(false)
      transport, calls = stub_daemon(health: { "ok" => true, "player" => nil })

      with_player(transport) { post "/v1/chat/music/random" }

      expect(response).to have_http_status(:forbidden)
      expect(calls).to be_empty
    end

    # Fail closed if this action ever stops being classified as a writer. The
    # `BENTO_MUSIC_ENABLED` flag gates Bento's tool handlers, not this Pedro-owned
    # console control.
    it "refuses if music_play is classified as read-only" do
      login_as owner, scope: :user
      allow(BentoTool).to receive(:writing?).with("music_play").and_return(false)
      transport, calls = stub_daemon(health: { "ok" => true, "player" => nil })

      with_player(transport) { post "/v1/chat/music/random" }

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq("error" => "música não habilitada")
      expect(calls).to be_empty
    end

    it "refuses an anonymous visitor" do
      transport, calls = stub_daemon(health: { "ok" => true, "player" => nil })

      with_player(transport) { post "/v1/chat/music/random" }

      expect(response).to have_http_status(:redirect)
      expect(calls).to be_empty
    end
  end

  describe "playing a track" do
    it "plays a random track and reports what is now playing" do
      login_as owner, scope: :user
      transport, calls = stub_daemon(
        health: { "ok" => true, "player" => { "running" => false, "path" => nil } },
        list: [ "one.mp3", "two.flac", "three.ogg" ],
        play: { "track" => "two.flac" }
      )

      with_player(transport) { post "/v1/chat/music/random" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq("stopped" => false, "track" => "two.flac")
      expect(calls).to include([ "GET", "/health" ], [ "GET", "/list" ], [ "POST", "/play" ])
    end

    # The library is drawn from the daemon's own listing. When it is empty there
    # is nothing to play and the button must say so rather than invent a track.
    it "reports an empty library as unavailable rather than guessing" do
      login_as owner, scope: :user
      transport, calls = stub_daemon(health: { "ok" => true, "player" => nil }, list: [])

      with_player(transport) { post "/v1/chat/music/random" }

      expect(response).to have_http_status(:service_unavailable)
      expect(response.parsed_body).to eq("error" => "a biblioteca está vazia")
      expect(calls.map(&:last)).not_to include("/play")
    end

    it "reports a rejected track as unprocessable" do
      login_as owner, scope: :user
      transport = lambda do |request|
        case request.path
        when "/health" then json_response(200, { "ok" => true, "player" => nil })
        when "/list" then json_response(200, { "tracks" => [ "one.mp3" ] })
        when "/play" then json_response(404, { "error" => "não encontrado" })
        else json_response(500, {})
        end
      end

      with_player(transport) { post "/v1/chat/music/random" }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to eq("error" => "não encontrado")
    end

    it "reports an unreachable daemon as unavailable" do
      login_as owner, scope: :user
      transport = lambda do |request|
        case request.path
        when "/health" then json_response(200, { "ok" => true, "player" => nil })
        when "/list" then json_response(200, { "tracks" => [ "one.mp3" ] })
        else json_response(503, {})
        end
      end

      with_player(transport) { post "/v1/chat/music/random" }

      expect(response).to have_http_status(:service_unavailable)
      expect(response.parsed_body).to eq("error" => "HTTP 503")
    end
  end

  describe "the toggle" do
    # Second press means stop. Reported with the basename of what was playing,
    # never the full path the daemon holds.
    it "stops instead of playing when our track is already going" do
      login_as owner, scope: :user
      transport, calls = stub_daemon(
        health: { "ok" => true, "player" => { "running" => true, "path" => "/music/bento/rosa.mp3" } },
        stop: { "stopped" => true }
      )

      with_player(transport) { post "/v1/chat/music/random" }

      expect(response.parsed_body).to eq("stopped" => true, "track" => "rosa")
      expect(calls).to include([ "DELETE", "/play" ])
      expect(calls.map(&:last)).not_to include("/list")
    end

    # stop=1 is the explicit stop, which works even when nothing of ours is
    # playing -- the daemon is still asked, and its answer is passed through.
    it "honours an explicit stop request" do
      login_as owner, scope: :user
      transport, calls = stub_daemon(
        health: { "ok" => true, "player" => nil },
        stop: { "stopped" => false }
      )

      with_player(transport) { post "/v1/chat/music/random", params: { stop: "1" } }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq("stopped" => false, "track" => nil)
      expect(calls).to include([ "DELETE", "/play" ])
    end
  end

  describe "choosing the track" do
    # A second press must not hand back the song already playing, so the current
    # one is excluded from the pool. Excluding by BASENAME is what keeps a full
    # daemon path from changing the comparison.
    it "excludes the track that is already playing" do
      login_as owner, scope: :user
      # running is true but not a Hash-runnable player for the toggle: use stop=1
      # style probing instead by asking for a play with nothing running, then
      # assert the exclusion through the private path with a mixed pool.
      controller_instance = described_class.new
      transport, = stub_daemon(health: { "ok" => true, "player" => nil }, list: [ "a.mp3", "b.mp3" ])
      with_player(transport) do
        chosen = controller_instance.send(:random_track, { "path" => "/library/a.mp3" })
        expect(chosen).to eq("b.mp3")
      end
    end

    # With one track it IS the one playing. Returning nil here would strand the
    # button with no way to start anything, so the pool falls back to everything.
    it "keeps the current track available when it is the only one" do
      login_as owner, scope: :user
      controller_instance = described_class.new
      transport, = stub_daemon(health: { "ok" => true, "player" => nil }, list: [ "only.mp3" ])
      with_player(transport) do
        expect(controller_instance.send(:random_track, { "path" => "/library/only.mp3" })).to eq("only.mp3")
      end
    end

    it "treats a missing or non-hash player as nothing playing" do
      login_as owner, scope: :user
      controller_instance = described_class.new
      transport, = stub_daemon(health: { "ok" => true, "player" => nil }, list: [ "a.mp3" ])
      with_player(transport) do
        expect(controller_instance.send(:random_track, nil)).to eq("a.mp3")
        expect(controller_instance.send(:random_track, "not a hash")).to eq("a.mp3")
      end
    end
  end

  describe "when the daemon is not there at all" do
    it "reports the player as unavailable instead of raising" do
      login_as owner, scope: :user
      transport = ->(_request) { raise Errno::ECONNREFUSED }

      with_player(transport) { post "/v1/chat/music/random" }

      expect(response).to have_http_status(:service_unavailable)
      expect(response.parsed_body).to eq("error" => "o leitor não respondeu")
    end
  end
end
