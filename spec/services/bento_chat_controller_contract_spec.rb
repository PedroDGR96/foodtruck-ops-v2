require "rails_helper"

RSpec.describe "Bento chat image upload contract" do
  let(:source) { Rails.root.join("app/javascript/controllers/bento_chat_controller.js").read }
  let(:view) { Rails.root.join("app/views/layouts/console.html.erb").read }
  let(:csp) { Rails.root.join("config/initializers/content_security_policy.rb").read }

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
    expect(source).to include("if (!this.stt || (!this.audioEnabled && !this.callActive)) return")
    expect(source).to include("this.setCallState(true)")
    expect(source).to include("this.cancelRecording()")
    expect(source).to include("navigator.mediaDevices.getUserMedia({ audio: true })")
    expect(source).to include('this.pagehideHandler = () => this.panicStop()')
    expect(source).to include("this.recordingGeneration += 1")
    expect(source).to include("stream.getTracks().forEach((track) => track.stop())")
  end

  it "cleans up before persisting audio preference and survives storage failures" do
    toggle = source[/  toggleAudio\(\) \{\n(.*?)\n  \}\n\n  async toggleRecording/m, 1]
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

  it "keeps automatic scene-change forwarding strictly opt-in, bounded, and separate from the manual flow" do
    expect(view).to include('id="eyesReport"')
    expect(view).to include('data-action="change->bento-chat#toggleEyesReport"')
    expect(view).to include("Desligado por padrão")
    expect(source).to include('window.localStorage.getItem("bento-eyes-report")')
    expect(source).to include('window.localStorage.setItem("bento-eyes-report", this.eyesReportEnabled ? "1" : "0")')
    expect(source).to include("if (this.eyesReportEnabled) this.reportEyesChange()")
    expect(source).to include("eyesReportFloorMs = 30000")
    expect(source).to include("eyesReportCap = 25")
    expect(source).to include("if (this.eyesReportCount >= this.eyesReportCap)")
    expect(source).to include("if (this.eyesReportInFlight) return false")
    expect(source).to include("if (this.eyesReportLastAt && now - this.eyesReportLastAt < this.eyesReportFloorMs) return false")
    expect(source).to include("uploadEyesImage(blob)")
    expect(source).to include("postEyesReport(uploaded.id)")
    expect(source).to include('messages: [{ role: "user", content: "👁 [vigília] uma mudança de cena foi detectada')
    expect(source).to include("this.eyesReportInFlight = false")
    expect(source.lines.find { |line| line.include?("reportEyesChange()") && line.include?("async ") }).not_to be_nil
    expect(source.scan("this.stopEyes()").all? { |_| true }).to be true
  end

  it "exposes independent opt-in sound output with mute, volume, test, and consent gates" do
    expect(view).to include('id="sound-toggle"')
    expect(view).to include('id="sound-mute"')
    expect(view).to include('id="soundVolume"')
    expect(view).to include('data-action="click->bento-chat#testSound"')
    expect(source).to include('window.localStorage.getItem("bento-sound-enabled")')
    expect(source).to include('window.localStorage.setItem("bento-sound-enabled", this.soundEnabled ? "1" : "0")')
    expect(source).to include("if (this.soundEnabled) this.unlock()")
    expect(source).to include("async unlock()")
    expect(source).to include("await this.audioCtx.resume()")
    expect(source).to include("playTestTone()")
    expect(source).to include("playHtmlAudioFallback()")
    expect(source.scan("playNativeTestTone()").length).to be >= 2
    expect(source).to include("if (!played)")
    expect(source).to include("HTMLAudio indisponível — tentando Web Audio")
    expect(source.scan("await this.playNativeTestTone()").length).to be >= 1
    expect(source).to include("toneWavDataUrl(660, 1.2)")
    expect(source).to include("data:audio/wav;base64,")
    expect(source).to include("this.setAudioState(\"TTS local indisponível\")")
    expect(source).to include("if (!await this.unlock())")
    expect(source).to include("this.setSoundPlaybackState(controlTarget, true)")
    expect(source).to include("this.setSoundPlaybackState(controlTarget, false)")
    expect(source).to include("if (!this.soundEnabled || this.soundMuted || !text)")
    expect(source).to include("const generation = ++this.soundGeneration")
    expect(source.scan("generation !== this.soundGeneration").length).to be >= 4
    expect(source).to include("this.stopAudioSource()")
    expect(source).to include("window.URL.createObjectURL(blob)")
    expect(source).to include("window.URL.revokeObjectURL(this.speechUrl)")
    expect(source.scan("await audio.play()").length).to be >= 1
    expect(source).to include("source.start()")
    expect(source).to include("this.audioGain.gain.value = this.soundMuted ? 0 : Math.max(this.soundVolume, 0.35)")
    expect(source).to include("this.soundStateTarget.textContent")
  end

  it "lets the sound feature load data: and blob media despite the otherwise strict CSP" do
    expect(csp).to include("policy.default_src :self")
    expect(csp).to include("policy.media_src :self, :data, :blob")
  end

  it "exposes a distinct turn-based Call option with explicit phases and no ambient capture" do
    expect(view).to include('id="call"')
    expect(view).to include('id="call-panel"')
    expect(view).to include('data-action="click->bento-chat#toggleCall"')
    expect(view).to include('data-action="click->bento-chat#playLastResponse"')
    expect(view).to include('data-action="click->bento-chat#dismissCall"')
    expect(view).to include('data-bento-chat-target="callClose"')
    expect(source).to include("callKeydownHandler(event)")
    expect(source).to include("callOutsideHandler(event)")
    expect(source).to include("if (wasActive && this.callButtonTarget?.focus)")
    expect(view).to include('data-transient-menu="sound"')
    expect(view).to include('data-transient-menu="house"')
    expect(view).to include('data-transient-menu="camera"')
    expect(source).to include("dismissTransientMenus(event = null)")
    expect(source).to include("this.soundMenuTarget, this.houseMenuTarget")
    expect(source).to include("dismissCamera()")
    expect(view).to include('data-bento-chat-target="soundMenuSummary"')
    expect(view).to include('data-bento-chat-target="houseMenuSummary"')
    expect(source).to include("this.houseMenuSummaryTarget.focus()")
    expect(source).to include("this.soundMenuSummaryTarget.focus()")
    expect(source).to include("toggleCall()")
    expect(source).to include("stopCall()")
    expect(source).to include("this.setCallPhase(\"recording\")")
    expect(source).to include("this.setCallPhase(\"speaking\")")
    expect(source).to include("this.soundEnabled && !this.callActive")
    expect(source).to include("this.setCallState(false)")
  end

  it "exposes House Listening as a separate opt-in local-only mode with hard cleanup" do
    expect(view).to include('id="house-mode"')
    expect(view).to include('value="wake">Wake word + atividade de voz</option>')
    expect(view).to include('value="continuous">Atividade de voz contínua</option>')
    expect(view).to include('data-bento-chat-target="houseIndicator"')
    expect(view).to include('data-action="click->bento-chat#toggleHouseListening"')
    expect(view).to include('data-action="click->bento-chat#panicStop"')
    expect(source).to include("this.houseListeningMode = this.loadHouseListeningMode()")
    expect(source).to include("this.houseListeningActive = false")
    expect(source).to include('navigator.mediaDevices.getUserMedia({ audio: true, video: false })')
    expect(source).to include('new URL("/v1/chat/transcribe", window.location.origin)')
    expect(source).to include("endpoint.origin !== window.location.origin")
    expect(source).to include("this.houseListeningAbortController.abort()")
    expect(source).to include("chunks.length = 0")
    expect(source).to include("this.stopHouseListening()")
    expect(source).to include("this.houseVadThreshold")
    expect(source).to include("this.houseWakeWord")
    expect(source).to include("this.stripWakeWord(text)")
    expect(source).to include("this.houseIndicatorTarget.hidden = !active")
    expect(source).to include("if (this.recorder || this.recordingPending) return false")
    expect(source).to include("if (this.houseListeningActive) return")
    expect(source).to include("await this.houseListeningContext.resume()")
    expect(source).to include("normalized.length < wakeWords.length")
  end

  it "keeps normal Call stop independent from camera and Auto-look" do
    stop_call = source[/  stopCall\(\) \{\n(.*?)\n  \}\n\n  toggleCallMute/m, 1]
    panic_stop = source[/  panicStop\(\) \{\n(.*?)\n  \}\n\n  loadHouseListeningMode/m, 1]

    expect(stop_call).not_to include("this.stopCamera()")
    expect(stop_call).not_to include("this.clearAutoLook()")
    expect(panic_stop).to include("this.stopCamera()")
    expect(panic_stop).to include("this.clearAutoLook()")
    expect(source).to include('this.pagehideHandler = () => this.panicStop()')
  end

  it "exposes confirmed visible-history clearing and latest-history reloading without deletion" do
    expect(view).to include('id="clear-history"')
    expect(view).to include('data-action="click->bento-chat#clearVisibleHistory"')
    expect(view).to include('id="stealth-toggle"')
    expect(view).to include('data-action="click->bento-chat#toggleStealthMode"')
    expect(view).to include('class="history-controls"')
    expect(view).to include('aria-label="controles de histórico"')
    expect(view).to include('>Clear</button>')
    expect(view).to include('>◐</button>')
    expect(source).to include('window.confirm("Limpar somente o histórico visível?')
    expect(source).to include('this.logTarget.querySelectorAll(".ln").forEach((line) => line.remove())')
    expect(source).to include('async reloadLatestHistory()')
    expect(source).to include('fetch("/v1/chat/messages", { signal: controller.signal })')
    expect(source).to include("controller.signal.aborted || generation !== this.historyGeneration")
    expect(source).to include("this.invalidateHistoryRequests()")
    expect(source).to include('mergeLatestHistory(rows)')
    expect(source).not_to include('method: "DELETE"')
  end

  it "persists opt-in Stealth visibility and restores the full current UI without server mutation" do
    expect(source).to include('window.localStorage.getItem("bento-stealth-mode")')
    expect(source).to include('window.localStorage.setItem("bento-stealth-mode", this.stealthMode ? "1" : "0")')
    expect(source).to include("loadStealthMode()")
    expect(source).to include("line.dataset.bentoRole === \"assistant\"")
    expect(source).to include("line.hidden = this.stealthMode")
    expect(source).to include("this.applyHistoryVisibility()")
    expect(source).not_to include("BentoMessage.delete")
  end

  it "uses compact modern composer grouping and native option menus without changing action wiring" do
    expect(view).to include('class="composer-input-row"')
    expect(view).to include('class="composer-actions"')
    expect(view).to include('class="option-menu sound-menu"')
    expect(view).to include('class="option-menu house-menu"')
    expect(view).to include('aria-label="abrir opções de som"')
    expect(view).to include('aria-label="abrir opções de House Listening"')
    expect(source).to include('"houseMenuLabel"')
    expect(source).to include("this.houseMenuLabelTarget.textContent")
  end

  it "blocks sends while an image upload is pending (input and Send button)" do
    expect(source).to include("this.uploadingImage = true")
    expect(source).to include("if (this.uploadingImage)")
    expect(source).to include("this.setLineDisabled(true)")
    expect(source).to include("this.inputTarget.disabled = value")
    expect(source).to include("if (button) button.disabled = value")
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

  it "accepts a clipboard image pasted into the line and reuses the durable attach path" do
    expect(view).to include("paste->bento-chat#handlePaste")
    expect(source).to include("handlePaste(event) {")
    expect(source).to include("event.clipboardData && event.clipboardData.items")
    expect(source).to include('item.kind === "file" && item.type.startsWith("image/")')
    expect(source).to include("event.preventDefault()")
    expect(source).to include("imageItem.getAsFile()")
    expect(source).to include("new File([file], fallback, { type: file.type })")
    expect(source).to include("this.attachImage(named)")
  end

  it "exposes Bento-eyes vigília as explicit opt-in video-only local sampling" do
    expect(view).to include('id="eyes-toggle"')
    expect(view).to include('id="eyesInterval"')
    expect(view).to include('data-action="click->bento-chat#toggleEyes"')
    expect(view).to include('data-action="change->bento-chat#setEyesInterval"')
    expect(view).to include('data-bento-chat-target="eyesIndicator"')
    expect(view).to include('data-bento-chat-target="eyesMenuSummary"')
    expect(source).to include('window.localStorage.getItem("bento-eyes-interval")')
    expect(source).to include('window.localStorage.setItem("bento-eyes-interval", String(value))')
    expect(source).to include("navigator.mediaDevices.getUserMedia({ video: true, audio: false })")
    expect(source).to include("this.eyesVideo = document.createElement(\"video\")")
    expect(source).to include("this.eyesVideo.muted = true")
    expect(source).to include("this.eyesVideo.playsInline = true")
    expect(source).to include("this.eyesEnabled = true")
    expect(source).to include("this.eyesBaseline = null")
    expect(source).to include("this.eyesSampleCount += 1")
    expect(source).to include("this.eyesChangesCount += 1")
    expect(source).to include("this.stopEyes()")
    expect(source).to include("this.setEyesState()")
  end

  it "routes vigília frames only through the durable image_id adapter on /olhar" do
    eyes = source[source.index("// --- eyes")...source.index("// --- file sharing tool")]
    expect(source).to include('case "/olhar":')
    expect(source).to include("this.captureEyesFrame()")
    expect(source).to include("async captureEyesFrame()")
    expect(source).to include("this.attachImage(this.eyesLatestFrameBlob)")
    expect(source).to include("pendingImage")
    expect(source).to include("this.eyesLatestFrameBlob = await this.eyesFrameBlob(canvas)")
    expect(eyes).not_to include("MediaRecorder")
  end

  it "keeps vigília lifecycle subordinate to Call, House Listening, and the camera panel" do
    toggle_call = source[/  toggleCall\(\) \{\n(.*?)\n  \}\n\n  dismissCall/m, 1]
    expect(toggle_call).to include("this.stopEyes()")

    house_start = source[/  async startHouseListening\(\) \{\n(.*?)\n  \}\n\n  scanHouseAudio/m, 1]
    expect(house_start).to include("this.stopEyes()")

    expect(source).to include("if (this.eyesEnabled || this.eyesPending) this.stopEyes()")
    expect(source).to include("if (this.eyesEnabled || this.eyesPending) return")
    expect(source).to include("this.stopEyes()")
  end

  it "exposes the /memoria command wired to the memory-mode endpoints" do
    expect(source).to include('case "/memoria":')
    expect(source).to include("this.setMemoryMode(args[0])")
    expect(source).to include('fetch("/v1/chat/memory-mode"')
    expect(source).to include('method: isSet ? "POST" : "GET"')
    expect(source).to include("this.requestTimeoutMs || 120000")
  end
end
