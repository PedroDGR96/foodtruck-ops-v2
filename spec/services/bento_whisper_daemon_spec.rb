require "rails_helper"
require "yaml"

RSpec.describe "bento-whisper daemon contract" do
  let(:daemon) { Rails.root.join("bin/bento-whisper.py").read }
  let(:unit) { Rails.root.join("config/systemd/bento-whisper.service").read }
  let(:config) { Rails.root.join("config/bento/stt.env.example").read }
  # YAML.load resolves anchors/aliases and `<<: [*a, *b]` merge-keys, giving the
  # effective per-service environment map instead of string-matching this file.
  let(:compose) { YAML.safe_load_file(Rails.root.join("compose.yml"), aliases: true) }

  it "exposes a local bounded raw-audio inference daemon" do
    expect(daemon).to include('HOST = "127.0.0.1"')
    expect(daemon).to include("PORT = 8091")
    expect(daemon).to include("MAX_AUDIO_BYTES = 10 * 1024 * 1024")
    expect(daemon).to include('self.path != "/inference"')
    expect(daemon).to include('content_type.startswith("audio/")')
  end

  it "normalizes through ffmpeg and invokes the local whisper CLI" do
    expect(daemon).to include('"-ar", "16000", "-ac", "1", "-f", "wav"')
    expect(daemon).to include('"-m",')
    expect(daemon).to include('"-l",')
    expect(daemon).to include('"pt",')
    expect(daemon).to include("capture_output=True")
  end

  it "accepts a valid model override and falls back from a missing model" do
    expect(daemon).to include('candidate = Path(configured).expanduser()')
    expect(daemon).to include("return candidate if candidate.exists() else FALLBACK_MODEL")
    expect(daemon).to include("if DEFAULT_MODEL.exists():")
    expect(daemon).to include("return FALLBACK_MODEL")
    expect(unit).to include('WHISPER_FALLBACK_MODEL=%h/Bento Local Builds/models/whisper/ggml-base.bin')
    expect(config).to include("WHISPER_FALLBACK_MODEL=~/Bento Local Builds/models/whisper/ggml-base.bin")
  end

  it "defines a restart-always systemd user unit and local configuration" do
    expect(unit).to include("ExecStart=%h/bentolocal-ops/bin/bento-whisper.py")
    expect(unit).to include("Restart=always")
    expect(unit).to include("RestartSec=3")
    expect(unit).to include("WantedBy=default.target")
    expect(config).to include("STT_ENABLED=1")
    expect(config).to include("STT_URL=http://host.docker.internal:8091")
  end

  describe "resolved compose config" do
    it "runs the dev app services on the host network so they reach loopback daemons" do
      %w[web worker tailwind].each do |service|
        expect(compose["services"][service]["network_mode"]).to eq("host")
      end
      expect(compose.dig("services", "web", "command")).to include("-b 127.0.0.1").and include("-p 4002")
    end

    it "merges the base env into host-network services (secrets hardening + watchdog survive)" do
      %w[web worker tailwind].each do |service|
        env = compose.dig("services", service, "environment")
        expect(env["VIPS_BLOCK_UNTRUSTED"]).to eq("1")
        expect(env["ACTIVE_RECORD_ENCRYPTION_KEY_BASE"]).to be_present
        %w[RAILS_MAX_THREADS FILE_WATCHER_POLLING LISTEN_POLLING LANG].each do |key|
          expect(env).to have_key(key)
        end
      end
    end

    it "points STT/LM at the host loopback and enables STT by default" do
      env = compose.dig("services", "web", "environment")
      expect(env["STT_URL"]).to eq("http://127.0.0.1:8091")
      expect(env["STT_ENABLED"]).to eq("${STT_ENABLED:-1}")
      expect(env["LM_STUDIO_URL"]).to eq("http://127.0.0.1:8000")
      # The db port is per-worktree (bin/worktree-env), not a fixed 5435.
      expect(env["DATABASE_URL"]).to include("127.0.0.1:${DB_PORT")
    end

    it "keeps the test service on the bridge with the db-adjacent URLs and base env" do
      test = compose["services"]["test"]
      expect(test["network_mode"]).to be_nil
      env = test["environment"]
      # The test DB name is per-worktree (bin/worktree-env), not a fixed one.
      expect(env["DATABASE_URL"]).to include("@db:5432/${TEST_DB")
      expect(env["REDIS_URL"]).to eq("redis://redis:6379/1")
      expect(env["VIPS_BLOCK_UNTRUSTED"]).to eq("1")
    end
  end
end
