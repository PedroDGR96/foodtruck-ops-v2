require "rails_helper"

RSpec.describe "Bento chat image upload contract" do
  let(:source) { Rails.root.join("app/javascript/controllers/bento_chat_controller.js").read }
  let(:view) { Rails.root.join("app/views/layouts/console.html.erb").read }

  it "exposes Smart/Fast selection, persists it locally, and sends the selected mode" do
    expect(view).to include('value="smart">Smart</option>')
    expect(view).to include('value="fast">Fast</option>')
    expect(source).to include('window.localStorage.getItem("bento-chat-mode")')
    expect(source).to include('window.localStorage.setItem("bento-chat-mode", this.mode)')
    expect(source).to include("mode: this.mode")
    expect(source).to include('return "smart"')
  end

  it "defaults mobile-capable clients to Fast and desktop-capable clients to Smart" do
    expect(source).to include("navigator.userAgentData")
    expect(source).to include('navigator.userAgentData.mobile) {')
    expect(source).to include('/Android|iPhone|iPad|iPod|IEMobile|Opera Mini|Mobile/i')
    expect(source).to include("touchCapableDevice()")
    expect(source).to include("navigator.maxTouchPoints")
    expect(source).to include('"ontouchstart" in window')
    expect(source).to include('window.matchMedia("(pointer: coarse)").matches')
    expect(source.index("this.touchCapableDevice()")).to be > source.index("navigator.userAgentData")
    expect(source).to include('return "smart"')
  end

  it "lets an explicit persisted choice override the device default" do
    expect(source).to include('if (stored === "smart" || stored === "fast") return stored')
    expect(source).to include('window.localStorage.setItem("bento-chat-mode", this.mode)')
  end

  it "exposes an explicit local camera preview with snapshot-only capture and cleanup" do
    expect(view).to include('id="camera-panel"')
    expect(view).to include('data-bento-chat-target="cameraPreview"')
    expect(view).to include('data-action="click->bento-chat#toggleCamera"')
    expect(view).to include('data-action="click->bento-chat#captureSnapshot"')
    expect(source).to include("navigator.mediaDevices?.getUserMedia")
    expect(source).to include('video: { facingMode: "user" }')
    expect(source).to include("audio: false")
    expect(source).to include("this.cameraStream.getTracks().forEach((track) => track.stop())")
    expect(source).to include("canvas.toBlob")
    expect(source).to include("this.attachImage(file)")
    expect(source).to include("this.cameraTarget.classList.toggle(\"active\", active)")
  end

  it "guards camera requests and cleans up on page lifecycle events" do
    expect(source).to include('window.addEventListener("pagehide", this.pagehideHandler)')
    expect(source).to include('window.removeEventListener("pagehide", this.pagehideHandler)')
    expect(source).to include("this.cameraGeneration += 1")
    expect(source).to include("this.cameraPending = false")
    expect(source).to include("if (this.cameraPending)")
    expect(source).to include("if (generation !== this.cameraGeneration)")
    expect(source).to include("stream.getTracks().forEach((track) => track.stop())")
    expect(source).to include("await this.cameraPreviewTarget.play()")
  end

  it "exposes persistent opt-in audio and call state with explicit cleanup" do
    expect(view).to include('id="audio-toggle"')
    expect(view).to include('data-bento-chat-target="callIndicator"')
    expect(view).to include('data-action="click->bento-chat#toggleAudio"')
    expect(source).to include('window.localStorage.getItem("bento-audio-enabled")')
    expect(source).to include('window.localStorage.setItem("bento-audio-enabled", this.audioEnabled ? "1" : "0")')
    expect(source).to include("if (!this.stt || !this.audioEnabled) return")
    expect(source).to include("this.setCallState(true)")
    expect(source).to include("this.cancelRecording()")
    expect(source).to include("navigator.mediaDevices.getUserMedia({ audio: true })")
    expect(source).to include('this.pagehideHandler = () => {')
    expect(source).to include("this.recordingGeneration += 1")
    expect(source).to include("stream.getTracks().forEach((track) => track.stop())")
  end

  it "cleans up before persisting audio preference and survives storage failures" do
    toggle = source[/  toggleAudio\(\) \{\n(.*?)\n  \}\n\n  setCallState/m, 1]
    expect(toggle.index("this.cancelRecording()")).to be < toggle.index("this.setAudioEnabledState()")
    expect(toggle.index("this.setAudioEnabledState()")).to be < toggle.index("localStorage.setItem")
    expect(source).to include("catch (_) {\n      return this.audioEnabled")
    expect(source).to include("if (this.stoppingRecording)")
    expect(source).to include("if (!recorder || !chunks.length) return")
    expect(source).to include("this.recordingGeneration += 1")
  end

  it "requires explicit consent for Ask Bento to look and timed Auto-look snapshots" do
    expect(view).to include('data-action="click->bento-chat#requestLook"')
    expect(view).to include('data-action="change->bento-chat#toggleAutoLook"')
    expect(view).to include('data-bento-chat-target="lookCountdown"')
    expect(source).to include('fetch("/v1/chat/look"')
    expect(source).to include('event: "look_requested"')
    expect(source).to include("this.cameraStream")
    expect(source).to include("interval < 30")
    expect(source).to include("interval > 3600")
    expect(source).to include("this.clearAutoLook()")
    expect(source).to include("this.clearAutoLookTimers()")
    expect(source).to include("this.captureSnapshot()")
    expect(source).to include("this.lookRequestActive = false")
  end

  it "blocks sends while an image upload is pending" do
    expect(source).to include("this.uploadingImage = true")
    expect(source).to include("if (this.uploadingImage)")
    expect(source).to include("this.inputTarget.disabled = true")
  end

  it "wires MediaRecorder to the local STT endpoint and composer" do
    expect(source).to include("navigator.mediaDevices.getUserMedia({ audio: true })")
    expect(source).to include("new window.MediaRecorder")
    expect(source).to include('fetch("/v1/chat/transcribe"')
    expect(source).to include('"Content-Type": blob.type')
    expect(source).to include("this.inputTarget.value = current ? `${current} ${text}` : text")
    expect(source).to include('this.consoleLine(`[audio] erro de transcrição (HTTP ${response.status})`, "err")')
  end

  it "keeps the image until a completion succeeds and restores input after upload outcomes" do
    completions_body = source[/  completionsBody\(text\) \{\n(.*?)\n  \}\n\n  runCommand/m, 1]

    expect(completions_body).to include("body.image_id = pending.id")
    expect(completions_body).not_to include("this.pendingImage = null")
    expect(source).to include("this.clearPendingImage()")
    expect(source).to include("this.finishImageUpload()")
    expect(source.scan("this.finishImageUpload()").length).to be >= 3
  end
end
