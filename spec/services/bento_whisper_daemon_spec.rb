require "rails_helper"

RSpec.describe "bento-whisper daemon contract" do
  let(:daemon) { Rails.root.join("bin/bento-whisper.py").read }
  let(:unit) { Rails.root.join("config/systemd/bento-whisper.service").read }
  let(:config) { Rails.root.join("config/bento/stt.env.example").read }
  let(:compose) { Rails.root.join("compose.yml").read }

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
    expect(compose).to include("STT_ENABLED: ${STT_ENABLED:-1}")
    expect(compose).to include("STT_URL: http://127.0.0.1:8091")
    expect(compose).to include("network_mode: host")
  end
end
