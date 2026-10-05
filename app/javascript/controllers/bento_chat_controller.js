import { Controller } from "@hotwired/stimulus"

// Ports the daemon's terminal-style send() and survives phone suspension:
// mobile browsers kill in-flight fetches on screen lock, but the server keeps
// generating and persists everything. So the console never trusts the POST
// response to render — it reconciles from GET /v1/chat/messages by message id,
// on reply, on network failure, on returning to the tab, and on a retry poll
// while the server still holds an unanswered user row. No duplicate rows, no
// lost replies, no sessionStorage replay.
//
// Slash commands (client-side, never reach the model):
//   /share [nome]  — pick a file to share with Bento (upload; param name frees)
//   /share *termo* — search already-shared files by name/note, click to download
//   /files         — list files already shared, click a line to download
//   /som           — speak a test phrase to verify the audio path
// Assistant replies may carry an `@file:name` / `@fim` block; the client
// downloads the produced file and clips the block out of display and speech.
//
// SEAM MAP (documented 2026-09-27; the file is intentionally still ONE
// Stimulus controller — see below for why it was NOT split yet):
//   Core/chat loop .... connect/disconnect, send/postMessage/completionsBody,
//                        runCommand, mode/line lock, renderRow/appendLine,
//                        scheduleReconcile/syncNow/forceSync + progress bar
//   Call ............... setCallState/setCallPhase/toggleCall/dismissCall/
//                        stopCall/toggleCallMute + Escape/outside coordinators
//                        (dismissTransientMenus/dismissMenus, panicStop)
//   House Listening .... loadHouse*/setHouseMode/configureHouseListening/
//                        setHouseState/toggleHouseListening/scanHouseAudio/
//                        start+finishHouseUtterance/newHouseRecorder/
//                        normalizeHouseToken/stripWakeWord/stopHouseListening
//   Sound/TTS .......... loadSound*/setSoundState/toggleSound/toggleSoundMute/
//                        setSoundVolume/testSound/playLastResponse/
//                        toneWavDataUrl/stopTestTone/stopAudioSource/stopSpeaking
//   Camera + Auto-look . toggleCamera/stopCamera/captureSnapshot/setCameraActive/
//                        requestLook/toggleAutoLook/scheduleAutoLook/
//                        clearAutoLook*/setLookCountdown + paste/attach image
//   Bento-eyes ......... loadEyesInterval/setEyesInterval/toggleEyes/
//                        scheduleEyesSample/eyesLuminance/eyesDiff/eyesBlend/
//                        eyesFrameBlob/stopEyes/setEyesState + eyes report
//   History/Stealth .... loadStealthMode/toggleStealthMode/setStealthState/
//                        applyHistoryVisibility/invalidateHistoryRequests/
//                        clearVisibleHistory/mergeLatestHistory
//   Mic/file-share ..... pickFileToShare/toggleAudio/toggleRecording/
//                        stopRecording/cancelRecording/releaseRecordingStream/
//                        verifyAudio/attachFileBlock/extractFileBlock/saveDownload
// WHY NOT SPLIT YET: (1) every spec/javascript/*.test.mjs loads THIS file path
// and vm-evals it as a single class (`Controller.prototype.<method>`), so any
// moved method or added `import` line breaks all 91 tests UNCHANGED — the brief
// forbids editing tests; (2) console.html.erb binds 30 `bento-chat#action`
// handlers to this one controller id, and the brief forbids view edits, so new
// controller ids would have no wiring; (3) panicStop/dismissTransientMenus/send
// share AbortControllers, generations, streams and timers across all seams, so
// ownership transfer needs the test harness + view migration first. Safe first
// step: migrate the JS specs to import seam modules, then split seam by seam.
export default class extends Controller {
  static targets = ["log", "form", "input", "attach", "mic", "mode", "camera", "cameraPanel", "cameraPreview", "cameraSnapshot", "cameraClose", "audioToggle", "callIndicator", "lookRequest", "lookCountdown", "autoLook", "autoLookInterval", "soundToggle", "soundMute", "soundVolume", "soundState", "soundTest", "soundMenu", "soundMenuSummary", "playResponse", "callButton", "callPanel", "callState", "callRecording", "callListening", "callSpeaking", "callMute", "callStop", "callHear", "callClose", "clearHistory", "stealthToggle", "houseMode", "houseWakeWord", "houseVadThreshold", "houseSilence", "houseStart", "houseState", "houseIndicator", "housePanic", "houseMenu", "houseMenuSummary", "houseMenuLabel", "closeMenus", "eyesToggle", "eyesIndicator", "eyesInterval", "eyesMenu", "eyesMenuSummary", "eyesState", "eyesReport", "progressBar", "progressText", "progressFill"]

  connect() {
    this.host = this.formTarget.dataset.host || "user@bento"
    this.speech = this.formTarget.dataset.speech === "true"
    this.stt = this.formTarget.dataset.stt === "true"
    this.covert = this.formTarget.dataset.covert === "true"
    this.mode = this.loadMode()
    this.modeTarget.value = this.mode
    this.modeHandler = () => this.setMode()
    this.rendered = new Set()
    this.synced = false
    this.pendingImage = null
    const renderedResponses = Array.from(this.logTarget.querySelectorAll('[data-bento-role="assistant"][data-bento-content]'))
    this.lastResponseText = renderedResponses.length ? renderedResponses[renderedResponses.length - 1].dataset.bentoContent : ""
    this.logTarget.querySelectorAll(".ln[data-bento-id]")
      .forEach((el) => this.rendered.add(el.dataset.bentoId))
    this.attempts = 0
    // How many 8s repair polls run while a prompt row is still in flight
    // before the client gives up and asks for a reload. Generation is now
    // server-side (BentoPromptJob) and survives any browser/network drop, so
    // this cap is a stale-state safety valve rather than a failure path.
    this.reconcilePollMax = 225
    this.historyGeneration = 0
    this.historyReloadPending = false
    this.historyReloadAbortController = null
    this.reconcileAbortController = null
    this.syncStartedAt = null
    this.syncElapsedTimer = null
    this.chatAbortController = null
    // Visible Send button (optional element, not a Stimulus target) mirrors the
    // line lock so PC + phone can submit through the same form submit path.
    this.sendButtonElement = document.getElementById("send") || null
    this.cameraGeneration = 0
    this.cameraPending = false
    this.recordingGeneration = 0
    this.recordingPending = false
    this.autoLookEnabled = false
    this.autoLookSeconds = 60
    this.autoLookTimer = null
    this.autoLookCountdownTimer = null
    this.lookRequestActive = false
    this.audioEnabled = this.loadAudioEnabled()
    this.soundEnabled = this.loadSoundEnabled()
    this.soundMuted = this.loadSoundMuted()
    this.soundVolume = this.loadSoundVolume()
    this.soundGeneration = 0
    this.stealthMode = this.loadStealthMode()
    this.callActive = false
    this.callMuted = false
    this.callPhase = "ready"
    this.houseListeningMode = this.loadHouseListeningMode()
    this.houseWakeWord = this.loadHouseWakeWord()
    this.houseVadThreshold = this.loadHouseVadThreshold()
    this.houseSilenceMs = this.loadHouseSilenceMs()
    this.houseListeningActive = false
    this.houseListeningPending = false
    this.houseListeningGeneration = 0
    this.houseListeningStream = null
    this.houseListeningContext = null
    this.houseListeningAnalyser = null
    this.houseListeningFrame = null
    this.houseListeningRecorder = null
    this.houseListeningChunks = []
    this.houseListeningAbortController = null
    this.houseSpeechActive = false
    this.houseSpeechStartedAt = null
    this.houseSilenceStartedAt = null
    this.houseProcessing = false
    this.houseTurnBusy = false
    // Bento-eyes Phase 1: opt-in local vigília. getUserMedia(video-only), canvas
    // sampling at a bounded interval, snapshot frames ONLY — never MediaRecorder,
    // never uploaded unless the user explicitly asks (via /olhar → durable
    // /v1/chat/files → image_id). All processing (scene-change diff) is local.
    // Sampling is per-session: any normal chat submission, Call, House Listening,
    // the camera panel, panic, pagehide/hidden, or unmount tears it down.
    this.eyesEnabled = false
    this.eyesPending = false
    this.eyesGeneration = 0
    this.eyesStream = null
    this.eyesVideo = null
    this.eyesTimer = null
    this.eyesInterval = this.loadEyesInterval()
    this.eyesThreshold = 0.06
    this.eyesBaseline = null
    this.eyesFrameCanvas = null
    this.eyesLatestFrameBlob = null
    this.eyesImageId = null
    this.eyesLastSampledAt = null
    this.eyesSampleCount = 0
    this.eyesChangesCount = 0
    this.eyesReportEnabled = this.loadEyesReport()
    this.eyesReportInFlight = false
    this.eyesReportLastAt = null
    this.eyesReportCount = 0
    this.eyesReportLimitNotified = false
    this.pagehideHandler = () => this.panicStop()
    window.addEventListener("pagehide", this.pagehideHandler)
    this.callKeydownHandler = (event) => {
      if (event.key !== "Escape") return
      if (this.dismissTransientMenus()) event.preventDefault()
    }
    this.callOutsideHandler = (event) => this.dismissTransientMenus(event)
    document.addEventListener("keydown", this.callKeydownHandler)
    document.addEventListener("click", this.callOutsideHandler)
    this.visibilityHandler = () => {
      if (document.visibilityState === "visible") this.reloadLatestHistory()
      else this.panicStop()
    }
    document.addEventListener("visibilitychange", this.visibilityHandler)
    // Server sync beyond the throttled repair timer: browser timers freeze on
    // hidden tabs, so re-poll immediately on focus and on reconnection so a
    // prompt answered while the tab was away shows up without a reload.
    this.focusHandler = () => this.syncNow()
    this.onlineHandler = () => this.syncNow()
    window.addEventListener("focus", this.focusHandler)
    window.addEventListener("online", this.onlineHandler)
    // The reply audio plays through an AudioContext; browsers only run it
    // after user activation, so the FIRST interaction anywhere primes it
    // (typing, tapping the log, tapping the input). Falls back gracefully.
    this.unlockHandler = () => this.unlock()
    document.addEventListener("pointerdown", this.unlockHandler, { once: true })
    document.addEventListener("touchstart", this.unlockHandler, { once: true })
    document.addEventListener("keydown", this.unlockHandler, { once: true })
    // Delegated downloads for /files lines.
    this.downloadHandler = (event) => {
      const line = event.target.closest(".ln[data-download-url]")
      if (!line) return
      window.location.href = line.dataset.downloadUrl
    }
    this.logTarget.addEventListener("click", this.downloadHandler)
    this.modeTarget.addEventListener("change", this.modeHandler)
    this.setCameraActive(false)
    if (this.houseModeTarget) this.houseModeTarget.value = this.houseListeningMode
    if (this.houseWakeWordTarget) this.houseWakeWordTarget.value = this.houseWakeWord
    if (this.houseVadThresholdTarget) this.houseVadThresholdTarget.value = String(this.houseVadThreshold)
    if (this.houseSilenceMsTarget) this.houseSilenceMsTarget.value = String(this.houseSilenceMs)
    if (this.eyesIntervalTarget) this.eyesIntervalTarget.value = String(this.eyesInterval)
    this.setAudioEnabledState()
    this.setSoundState()
    this.setCallState(false)
    this.setHouseState()
    this.setEyesState()
    this.setAudioState(this.soundEnabled ? "som pronto após interação" : "som off")
    this.setStealthState()
    this.scrollBottom()
    this.reloadLatestHistory()
  }

  disconnect() {
    window.removeEventListener("pagehide", this.pagehideHandler)
    document.removeEventListener("visibilitychange", this.visibilityHandler)
    window.removeEventListener("focus", this.focusHandler)
    window.removeEventListener("online", this.onlineHandler)
    document.removeEventListener("pointerdown", this.unlockHandler)
    document.removeEventListener("touchstart", this.unlockHandler)
    document.removeEventListener("keydown", this.unlockHandler)
    document.removeEventListener("keydown", this.callKeydownHandler)
    document.removeEventListener("click", this.callOutsideHandler)
    this.logTarget.removeEventListener("click", this.downloadHandler)
    this.modeTarget.removeEventListener("change", this.modeHandler)
    this.panicStop()
    if (this.audioCtx) this.audioCtx.close()
    clearTimeout(this.timeout)
  }

  setCallState(active) {
    this.callActive = active
    if (this.callButtonTarget) {
      this.callButtonTarget.classList.toggle("active", active)
      this.callButtonTarget.setAttribute("aria-pressed", active ? "true" : "false")
      this.callButtonTarget.title = active ? "encerrar chamada" : "iniciar chamada"
    }
    if (this.callPanelTarget) this.callPanelTarget.hidden = !active
    this.setAudioEnabledState()
    this.setCallPhase(active ? "listening" : "ready")
    this.setHouseState()
  }

  setCallPhase(phase) {
    this.callPhase = phase
    const active = this.callActive && !this.callMuted
    if (this.callStateTarget) this.callStateTarget.textContent = this.callMuted ? "chamada muda" : (active ? "chamada ativa" : "pronta para push-to-talk")
    if (this.callRecordingTarget) this.callRecordingTarget.hidden = !active || phase !== "recording"
    if (this.callListeningTarget) this.callListeningTarget.hidden = !active || phase !== "listening"
    if (this.callSpeakingTarget) this.callSpeakingTarget.hidden = !active || phase !== "speaking"
  }

  toggleCall() {
    if (this.callActive) this.stopCall()
    else {
      this.stopEyes()
      this.setCallState(true)
    }
  }

  dismissCall() {
    const wasActive = this.callActive
    this.stopCall()
    if (wasActive && this.callButtonTarget?.focus) this.callButtonTarget.focus()
    return wasActive
  }

  callKeydownHandler(event) {
    if (event.key !== "Escape") return false
    if (!this.dismissTransientMenus()) return false
    event.preventDefault()
    return true
  }

  callOutsideHandler(event) {
    return this.dismissTransientMenus(event)
  }

  dismissTransientMenus(event = null) {
    if (event?.target?.closest?.("#call-panel, #line, .camera-panel, #log, .option-menu")) return false
    let dismissed = false
    if (this.callActive) {
      this.dismissCall()
      dismissed = true
    }
    if (this.cameraStream || (this.cameraPanelTarget && !this.cameraPanelTarget.hidden)) {
      this.dismissCamera()
      dismissed = true
    }
    const soundWasOpen = Boolean(this.soundMenuTarget?.open)
    const houseWasOpen = Boolean(this.houseMenuTarget?.open)
    const eyesWasOpen = Boolean(this.eyesMenuTarget?.open)
    const menus = [this.soundMenuTarget, this.houseMenuTarget, this.eyesMenuTarget]
    menus.forEach((menu) => {
      if (menu?.open) {
        menu.open = false
        dismissed = true
      }
    })
    if (dismissed && houseWasOpen && this.houseMenuSummaryTarget?.focus) this.houseMenuSummaryTarget.focus()
    else if (dismissed && soundWasOpen && this.soundMenuSummaryTarget?.focus) this.soundMenuSummaryTarget.focus()
    else if (dismissed && eyesWasOpen && this.eyesMenuSummaryTarget?.focus) this.eyesMenuSummaryTarget.focus()
    return dismissed
  }

  dismissMenus() {
    return this.dismissTransientMenus()
  }

  dismissCamera() {
    const wasActive = Boolean(this.cameraStream || (this.cameraPanelTarget && !this.cameraPanelTarget.hidden))
    this.stopCamera()
    if (wasActive && this.cameraTarget?.focus) this.cameraTarget.focus()
    return wasActive
  }

  stopCall() {
    this.stopHouseListening()
    this.setCallState(false)
    this.callMuted = false
    this.cancelRecording()
    this.stopSpeaking()
    this.setCallPhase("ready")
  }

  toggleCallMute() {
    this.callMuted = !this.callMuted
    if (this.callMuted) {
      this.stopHouseListening()
      this.cancelRecording()
      this.stopSpeaking()
    }
    this.setCallPhase(this.callMuted ? "ready" : "listening")
  }

  panicStop() {
    this.invalidateHistoryRequests()
    this.stopCall()
    this.stopCamera()
    this.clearAutoLook()
    this.stopEyes()
    this.callMuted = false
    this.setCallState(false)
    this.setCallPhase("ready")
  }

  loadHouseListeningMode() {
    try {
      const stored = window.localStorage.getItem("bento-house-listening-mode")
      return stored === "wake" || stored === "continuous" ? stored : "off"
    } catch (_) {
      return "off"
    }
  }

  loadHouseWakeWord() {
    try {
      const stored = window.localStorage.getItem("bento-house-wake-word")
      return stored?.trim() || "Bento"
    } catch (_) {
      return "Bento"
    }
  }

  loadHouseVadThreshold() {
    try {
      const value = Number(window.localStorage.getItem("bento-house-vad-threshold"))
      return Number.isFinite(value) && value >= 0.005 && value <= 0.08 ? value : 0.015
    } catch (_) {
      return 0.015
    }
  }

  loadHouseSilenceMs() {
    try {
      const value = Number(window.localStorage.getItem("bento-house-silence-ms"))
      return Number.isInteger(value) && value >= 400 && value <= 5000 ? value : 1200
    } catch (_) {
      return 1200
    }
  }

  setHouseMode() {
    const selected = this.houseModeTarget.value
    this.houseListeningMode = selected === "wake" || selected === "continuous" ? selected : "off"
    try {
      window.localStorage.setItem("bento-house-listening-mode", this.houseListeningMode)
    } catch (_) {}
    if (this.houseListeningMode === "off") this.stopHouseListening()
    this.setHouseState()
    return this.houseListeningMode
  }

  configureHouseListening() {
    const wakeWord = this.houseWakeWordTarget.value.trim()
    const threshold = Number(this.houseVadThresholdTarget.value)
    const silenceMs = Number(this.houseSilenceMsTarget.value)
    if (this.houseListeningMode === "wake" && !wakeWord) return false
    if (!Number.isFinite(threshold) || threshold < 0.005 || threshold > 0.08) return false
    if (!Number.isInteger(silenceMs) || silenceMs < 400 || silenceMs > 5000) return false
    this.houseWakeWord = wakeWord || this.houseWakeWord
    this.houseVadThreshold = threshold
    this.houseSilenceMs = silenceMs
    try {
      window.localStorage.setItem("bento-house-wake-word", this.houseWakeWord)
      window.localStorage.setItem("bento-house-vad-threshold", String(threshold))
      window.localStorage.setItem("bento-house-silence-ms", String(silenceMs))
    } catch (_) {}
    return true
  }

  setHouseState() {
    const active = this.houseListeningActive && this.callActive && !this.callMuted
    if (this.houseStartTarget) {
      this.houseStartTarget.textContent = active ? "Parar escuta" : "Ativar escuta local"
      this.houseStartTarget.setAttribute("aria-pressed", active ? "true" : "false")
      this.setSoundPlaybackState(this.houseStartTarget, this.houseListeningPending)
    }
    if (this.houseIndicatorTarget) {
      this.houseIndicatorTarget.hidden = !active
      this.houseIndicatorTarget.textContent = active ? "● sempre escutando — local" : ""
    }
    if (this.houseStateTarget) {
      this.houseStateTarget.textContent = active ? (this.houseProcessing ? "processando localmente" : "escuta contínua local") : "desligado"
    }
    if (this.houseMenuLabelTarget) {
      this.houseMenuLabelTarget.textContent = this.houseListeningMode === "wake" ? "Wake + VAD" : (this.houseListeningMode === "continuous" ? "VAD contínua" : "Desligado")
    }
  }

  toggleHouseListening() {
    if (this.houseListeningActive) this.stopHouseListening()
    else this.startHouseListening()
  }

  async startHouseListening() {
    if (this.houseListeningActive || this.houseListeningPending) return false
    if (!this.callActive || this.callMuted) return false
    if (this.recorder || this.recordingPending) return false
    if (this.eyesEnabled || this.eyesPending) this.stopEyes()
    if (this.houseListeningMode === "off" || !this.configureHouseListening()) return false
    if (!this.stt || !navigator.mediaDevices?.getUserMedia || !window.MediaRecorder) {
      this.setHouseState()
      return false
    }
    const AudioContextClass = window.AudioContext || window.webkitAudioContext
    if (!AudioContextClass) return false

    const generation = ++this.houseListeningGeneration
    this.houseListeningPending = true
    this.setSoundPlaybackState(this.houseStartTarget, true)
    this.houseListeningStream = null
    try {
      const stream = await navigator.mediaDevices.getUserMedia({ audio: true, video: false })
      if (generation !== this.houseListeningGeneration) {
        stream.getTracks().forEach((track) => track.stop())
        return false
      }
      this.houseListeningStream = stream
      this.houseListeningContext = new AudioContextClass()
      await this.houseListeningContext.resume()
      const analyser = this.houseListeningContext.createAnalyser()
      analyser.fftSize = 1024
      this.houseListeningAnalyser = analyser
      this.houseListeningSamples = new Float32Array(analyser.fftSize)
      this.houseListeningContext.createMediaStreamSource(stream).connect(analyser)
      this.houseListeningActive = true
      this.houseListeningPending = false
      this.houseListeningAbortController = new window.AbortController()
      this.houseListeningRecorder = null
      this.houseListeningChunks = []
      this.houseSpeechActive = false
      this.houseSpeechStartedAt = null
      this.houseSilenceStartedAt = null
      this.houseProcessing = false
      this.houseTurnBusy = false
      this.setHouseState()
      this.scanHouseAudio(generation)
      return true
    } catch (_) {
      if (generation === this.houseListeningGeneration) this.stopHouseListening()
      return false
    } finally {
      if (generation === this.houseListeningGeneration) this.houseListeningPending = false
    }
  }

  scanHouseAudio(generation = this.houseListeningGeneration) {
    if (!this.houseListeningActive || generation !== this.houseListeningGeneration || !this.houseListeningAnalyser) return
    this.houseListeningAnalyser.getFloatTimeDomainData(this.houseListeningSamples)
    let energy = 0
    for (const sample of this.houseListeningSamples) energy += sample * sample
    const level = Math.sqrt(energy / this.houseListeningSamples.length)
    const now = performance.now()
    const speaking = level >= this.houseVadThreshold && !this.houseProcessing && !this.houseTurnBusy
    if (speaking) {
      this.houseSilenceStartedAt = null
      if (!this.houseSpeechActive && !this.startHouseUtterance(generation)) return
    } else if (this.houseSpeechActive) {
      this.houseSilenceStartedAt ||= now
      if (now - this.houseSilenceStartedAt >= this.houseSilenceMs) this.finishHouseUtterance(generation)
    }
    this.houseListeningFrame = window.requestAnimationFrame(() => this.scanHouseAudio(generation))
  }

  startHouseUtterance(generation) {
    if (!this.houseListeningActive || generation !== this.houseListeningGeneration || this.houseProcessing || this.houseTurnBusy) return false
    this.houseSpeechActive = true
    this.houseSpeechStartedAt = performance.now()
    this.houseListeningChunks = []
    try {
      this.houseListeningRecorder = this.newHouseRecorder(generation)
      this.houseListeningRecorder.start()
      return true
    } catch (_) {
      this.stopHouseListening()
      return false
    }
  }

  newHouseRecorder(generation) {
    const mimeType = ["audio/mp4", "audio/webm;codecs=opus", "audio/webm"].find((type) => window.MediaRecorder.isTypeSupported(type))
    const recorder = new window.MediaRecorder(this.houseListeningStream, mimeType ? { mimeType } : {})
    recorder.addEventListener("dataavailable", (event) => {
      if (generation === this.houseListeningGeneration && this.houseSpeechActive && event.data.size) this.houseListeningChunks.push(event.data)
    })
    recorder.addEventListener("stop", () => this.processHouseUtterance(generation, recorder))
    return recorder
  }

  finishHouseUtterance(generation) {
    if (!this.houseSpeechActive || generation !== this.houseListeningGeneration) return
    this.houseSpeechActive = false
    this.houseSilenceStartedAt = null
    if (this.houseListeningRecorder && this.houseListeningRecorder.state !== "inactive") this.houseListeningRecorder.stop()
  }

  async processHouseUtterance(generation, recorder) {
    if (generation !== this.houseListeningGeneration || !this.houseListeningActive) return
    this.houseProcessing = true
    this.houseListeningRecorder = null
    const chunks = this.houseListeningChunks || []
    this.houseListeningChunks = []
    this.houseProcessing = true
    this.setHouseState()
    let blob = chunks.length ? new Blob(chunks, { type: recorder.mimeType || "audio/webm" }) : null
    chunks.length = 0
    try {
      const text = blob ? await this.transcribeHouseAudio(blob, this.houseListeningAbortController?.signal) : ""
      if (generation !== this.houseListeningGeneration || !this.houseListeningActive || this.callMuted) return
      const recognized = this.houseListeningMode === "wake" ? this.stripWakeWord(text) : text.trim()
      if (recognized) {
        this.houseTurnBusy = true
        this.postMessage(recognized)
      }
    } finally {
      blob = null
      this.houseProcessing = false
      if (generation === this.houseListeningGeneration) {
        this.houseSpeechActive = false
        this.setHouseState()
      }
    }
  }

  async transcribeHouseAudio(blob, signal) {
    const endpoint = new URL("/v1/chat/transcribe", window.location.origin)
    if (endpoint.origin !== window.location.origin) return ""
    const controller = new (window.AbortController || AbortController)()
    const forwardAbort = () => controller.abort()
    signal?.addEventListener?.("abort", forwardAbort)
    const timeout = setTimeout(() => controller.abort(), this.requestTimeoutMs || 120000)
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content || ""
    try {
      const response = await fetch(endpoint, {
        method: "POST",
        headers: { "Content-Type": blob.type, "X-CSRF-Token": csrf },
        body: blob,
        signal: controller.signal
      })
      if (!response.ok) return ""
      const payload = await response.json().catch(() => null)
      return String(payload?.text || "").trim()
    } catch (_) {
      return ""
    } finally {
      clearTimeout(timeout)
      signal?.removeEventListener?.("abort", forwardAbort)
    }
  }

  normalizeHouseToken(value) {
    return String(value || "").normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase().replace(/[^\p{L}\p{N}\s]/gu, " ").trim().replace(/\s+/g, " ")
  }

  stripWakeWord(text) {
    const words = String(text || "").trim().split(/\s+/).filter(Boolean)
    const wakeWords = this.normalizeHouseToken(this.houseWakeWord).split(" ").filter(Boolean)
    if (!words.length || !wakeWords.length) return ""
    const normalized = words.map((word) => this.normalizeHouseToken(word))
    if (normalized.length < wakeWords.length || !wakeWords.every((word, offset) => normalized[offset] === word)) return ""
    return words.slice(wakeWords.length).join(" ").trim()
  }

  stopHouseListening() {
    this.houseListeningGeneration += 1
    this.houseListeningActive = false
    this.houseListeningPending = false
    this.houseTurnBusy = false
    this.houseProcessing = false
    this.houseSpeechActive = false
    this.houseSpeechStartedAt = null
    this.houseSilenceStartedAt = null
    if (this.houseListeningAbortController) {
      try { this.houseListeningAbortController.abort() } catch (_) {}
    }
    this.houseListeningAbortController = null
    if (this.houseListeningFrame) {
      try { window.cancelAnimationFrame(this.houseListeningFrame) } catch (_) {}
    }
    this.houseListeningFrame = null
    if (this.houseListeningRecorder && this.houseListeningRecorder.state !== "inactive") {
      try { this.houseListeningRecorder.stop() } catch (_) {}
    }
    this.houseListeningRecorder = null
    this.houseListeningChunks = []
    if (this.houseListeningStream) {
      try {
        this.houseListeningStream.getTracks().forEach((track) => {
          try { track.stop() } catch (_) {}
        })
      } catch (_) {}
    }
    this.houseListeningStream = null
    this.houseListeningAnalyser = null
    this.houseListeningSamples = null
    if (this.houseListeningContext) {
      try {
        const closing = this.houseListeningContext.close()
        if (closing?.catch) closing.catch(() => {})
      } catch (_) {}
    }
    this.houseListeningContext = null
    this.setHouseState()
  }

  async unlock() {
    if (!this.soundEnabled) return false
    const Ctx = window.AudioContext || window.webkitAudioContext
    if (!Ctx) {
      this.setAudioState("som indisponível")
      return false
    }
    try {
      if (!this.audioCtx) this.audioCtx = new Ctx()
      if (this.audioCtx.state === "suspended") await this.audioCtx.resume()
      if (this.audioCtx.state === "suspended") {
        this.setAudioState("áudio bloqueado — toque novamente")
        return false
      }
      this.setAudioState("som pronto")
      return true
    } catch (_) {
      this.setAudioState("áudio bloqueado — toque novamente")
      return false
    }
  }

  // Firefox on this box can pin a long-lived AudioContext to a dead output
  // (audibly silent while state stays "running"). Playback therefore uses a
  // freshly-created context (a fresh one renders — verified live); the old
  // context is retired, and a non-runnable fresh context falls back to the
  // existing one rather than losing an already-unlocked instance. The fresh
  // context only "running" when created inside a user gesture; after a
  // successful gesture play it becomes the unlocked context auto-replies use.
  async ensurePlaybackContext() {
    const Ctx = window.AudioContext || window.webkitAudioContext
    if (!Ctx) return this.audioCtx && this.audioCtx.state === "running" ? this.audioCtx : null
    let fresh = null
    try {
      fresh = new Ctx()
      if (fresh.state === "suspended") await fresh.resume()
    } catch (_) {
      fresh = null
    }
    if (fresh && fresh.state === "running") {
      if (this.audioCtx && this.audioCtx !== fresh) {
        try { this.audioCtx.close() } catch (_) {}
      }
      this.audioCtx = fresh
      this.audioGain = null
      return fresh
    }
    if (fresh) {
      try { fresh.close() } catch (_) {}
    }
    return this.audioCtx && this.audioCtx.state === "running" ? this.audioCtx : null
  }

  setAudioState(state) {
    const bar = document.querySelector("#bar .st")
    if (bar) bar.textContent = `── ${state}`
  }

  setSoundPlaybackState(target, loading) {
    if (!target) return
    target.disabled = loading
    target.setAttribute("aria-busy", loading ? "true" : "false")
  }

  setActionState(target, state) {
    if (!target) return
    target.disabled = state === "loading"
    target.setAttribute("aria-busy", state === "loading" ? "true" : "false")
    if (target.dataset) target.dataset.state = state
  }

  async playLastResponse() {
    if (!this.lastResponseText) {
      this.setAudioState("sem resposta para tocar")
      if (!this.covert) this.consoleLine("[audio] ainda não há resposta para tocar", "err")
      return
    }
    if (!this.soundEnabled) {
      this.setAudioState("som off — ative o som")
      return
    }
    this.setSoundPlaybackState(this.playResponseTarget, true)
    if (!await this.unlock()) {
      this.setAudioState("áudio bloqueado — toque novamente")
      this.setSoundPlaybackState(this.playResponseTarget, false)
      return
    }
    return this.speak(this.lastResponseText, { prompt: "play-response", control: "playResponse" })
  }

  loadStealthMode() {
    try {
      return window.localStorage.getItem("bento-stealth-mode") === "1"
    } catch (_) {
      return false
    }
  }

  toggleStealthMode() {
    this.stealthMode = !this.stealthMode
    try {
      window.localStorage.setItem("bento-stealth-mode", this.stealthMode ? "1" : "0")
    } catch (_) {}
    this.setStealthState()
    return this.stealthMode
  }

  setStealthState() {
    if (this.stealthToggleTarget) {
      this.stealthToggleTarget.classList.toggle("active", this.stealthMode)
      this.stealthToggleTarget.setAttribute("aria-pressed", this.stealthMode ? "true" : "false")
      this.stealthToggleTarget.setAttribute("aria-label", this.stealthMode ? "desativar modo stealth" : "ativar modo stealth")
      this.stealthToggleTarget.textContent = "◐"
      this.stealthToggleTarget.title = this.stealthMode ? "mostrar histórico completo" : "mostrar apenas a última resposta"
    }
    this.applyHistoryVisibility()
  }

  applyHistoryVisibility() {
    if (!this.logTarget) return
    const lines = Array.from(this.logTarget.querySelectorAll(".ln[data-bento-id]"))
    const latest = lines.findLast((line) => line.dataset.bentoRole === "assistant") || lines[lines.length - 1]
    const latestId = latest?.dataset.bentoId
    lines.forEach((line) => {
      line.hidden = this.stealthMode && line.dataset.bentoId !== latestId
    })
    this.logTarget.querySelectorAll(".pending").forEach((line) => { line.hidden = false })
  }

  invalidateHistoryRequests() {
    this.historyGeneration += 1
    if (this.historyReloadAbortController) {
      try { this.historyReloadAbortController.abort() } catch (_) {}
    }
    this.historyReloadAbortController = null
    if (this.reconcileAbortController) {
      try { this.reconcileAbortController.abort() } catch (_) {}
    }
    this.reconcileAbortController = null
    this.historyReloadPending = false
    this.reconciling = false
  }

  clearVisibleHistory() {
    if (!window.confirm("Limpar somente o histórico visível? O histórico do servidor será preservado.")) return false
    this.invalidateHistoryRequests()
    this.logTarget.querySelectorAll(".ln").forEach((line) => line.remove())
    this.lastResponseText = ""
    this.attempts = 0
    clearTimeout(this.timeout)
    this.applyHistoryVisibility()
    return true
  }

  async reloadLatestHistory() {
    if (this.historyReloadPending) return false
    const generation = this.historyGeneration
    const controller = new window.AbortController()
    this.historyReloadAbortController = controller
    this.historyReloadPending = true
    let historyReloadTimeout = null
    try {
      historyReloadTimeout = setTimeout(() => controller.abort(), this.requestTimeoutMs || 120000)
      const response = await fetch("/v1/chat/messages", { signal: controller.signal })
      if (!response.ok || controller.signal.aborted || generation !== this.historyGeneration) return false
      const rows = await response.json()
      if (controller.signal.aborted || generation !== this.historyGeneration) return false
      this.mergeLatestHistory(rows)
      this.synced = true
      this.attempts = 0
      this.applyHistoryVisibility()
      const last = rows[rows.length - 1]
      if (last && last.role === "user" && last.generation_status !== "failed" && last.generation_status !== "succeeded") {
        const startedAtMs = last.created_at ? new Date(last.created_at).getTime() : null
        this.showSyncProgress(last.generation_status === "running" ? "gerando resposta…" : "na fila do worker…", startedAtMs)
        this.scheduleReconcile(8000)
      } else {
        this.hideSyncProgress()
      }
      return true
    } catch (_) {
      return false
    } finally {
      clearTimeout(historyReloadTimeout)
      if (this.historyReloadAbortController === controller) this.historyReloadAbortController = null
      this.historyReloadPending = false
    }
  }

  mergeLatestHistory(rows) {
    const visibleIds = new Set(Array.from(this.logTarget.querySelectorAll(".ln[data-bento-id]")).map((line) => line.dataset.bentoId))
    let lastVisibleIndex = -1
    rows.forEach((row, index) => {
      if (visibleIds.has(row.id)) lastVisibleIndex = index
    })
    let changed = false
    let lastNewAssistant = null
    rows.slice(lastVisibleIndex + 1).forEach((row) => {
      if (!this.rendered.has(row.id)) {
        if (!this.covert) this.renderRow(row)
        changed = true
        if (row.role === "assistant") lastNewAssistant = row
      }
      this.rendered.add(row.id)
    })
    rows.forEach((row) => this.rendered.add(row.id))
    return { changed, lastNewAssistant }
  }

  loadSoundEnabled() {
    try {
      return window.localStorage.getItem("bento-sound-enabled") === "1"
    } catch (_) {
      return false
    }
  }

  loadSoundMuted() {
    try {
      return window.localStorage.getItem("bento-sound-muted") === "1"
    } catch (_) {
      return false
    }
  }

  loadSoundVolume() {
    try {
      const value = Number(window.localStorage.getItem("bento-sound-volume"))
      return Number.isFinite(value) && value >= 0 && value <= 1 ? value : 0.5
    } catch (_) {
      return 0.5
    }
  }

  setSoundState() {
    if (this.soundToggleTarget) {
      this.soundToggleTarget.classList.toggle("active", this.soundEnabled)
      this.soundToggleTarget.setAttribute("aria-pressed", this.soundEnabled ? "true" : "false")
      this.soundToggleTarget.title = this.soundEnabled ? "desativar som" : "ativar som"
    }
    if (this.soundMuteTarget) {
      this.soundMuteTarget.textContent = this.soundMuted ? "🔇" : "🔈"
      this.soundMuteTarget.title = this.soundMuted ? "ativar áudio" : "silenciar"
    }
    if (this.soundVolumeTarget) this.soundVolumeTarget.value = this.soundVolume
    if (this.soundStateTarget) this.soundStateTarget.textContent = !this.soundEnabled ? "som off" : (this.soundMuted ? "som mudo" : "som ligado")
  }

  toggleSound() {
    this.stopSpeaking()
    this.soundEnabled = !this.soundEnabled
    this.setSoundState()
    if (this.soundEnabled) this.unlock()
    try {
      window.localStorage.setItem("bento-sound-enabled", this.soundEnabled ? "1" : "0")
    } catch (_) {
      return this.soundEnabled
    }
    return this.soundEnabled
  }

  toggleSoundMute() {
    this.soundMuted = !this.soundMuted
    this.setSoundState()
    if (this.soundMuted) this.stopSpeaking()
    try {
      window.localStorage.setItem("bento-sound-muted", this.soundMuted ? "1" : "0")
    } catch (_) {
      return this.soundMuted
    }
    return this.soundMuted
  }

  setSoundVolume(value) {
    const volume = Number(value)
    if (!Number.isFinite(volume) || volume < 0 || volume > 1) return
    this.soundVolume = volume
    if (this.audioGain) this.audioGain.gain.value = this.soundMuted ? 0 : volume
    try {
      window.localStorage.setItem("bento-sound-volume", String(volume))
    } catch (_) {
      return volume
    }
  }

  async testSound() {
    if (!this.soundEnabled) {
      this.setAudioState("som off — ative o som")
      if (!this.covert) this.consoleLine("[audio] ative a saída de som primeiro", "err")
      return false
    }
    if (this.soundMuted) {
      this.setAudioState("som mudo")
      return false
    }
    this.setAudioState(`teste clicado (vol ${this.soundVolume}, ctx ${this.audioCtx?.state ?? "none"})`)
    this.setSoundPlaybackState(this.soundTestTarget, true)
    // Media elements are the output path proven audible on this box, so the
    // test tries them first; Web Audio is only the fallback.
    let played = await this.playNativeTestTone()
    if (!played) {
      this.setAudioState("HTMLAudio indisponível — tentando Web Audio")
      played = await this.playTestTone()
      if (!played) this.setAudioState("áudio sem saída disponível")
    }
    this.setSoundPlaybackState(this.soundTestTarget, false)
    return played
  }

  async playNativeTestTone() {
    if (this.soundMuted) {
      this.setAudioState("som mudo")
      return false
    }
    const AudioConstructor = window.Audio || window.HTMLAudioElement
    if (!AudioConstructor) {
      this.setAudioState("HTMLAudio indisponível")
      return false
    }
    try {
      const audio = new AudioConstructor(this.toneWavDataUrl(660, 1.2))
      audio.volume = this.soundMuted ? 0 : Math.max(this.soundVolume, 0.8)
      audio.onended = () => {
        if (this.testToneElement === audio) this.testToneElement = null
        this.setAudioState("tone ended")
      }
      audio.onerror = () => this.setAudioState("HTMLAudio falhou")
      this.testToneElement = audio
      const playback = audio.play()
      if (!playback?.then) {
        this.setAudioState("tone started (native)")
        return true
      }
      try {
        await playback
        this.setAudioState("tone started (native)")
        return true
      } catch (_) {
        this.setAudioState("HTMLAudio play rejeitou")
        return false
      }
    } catch (_) {
      this.setAudioState("HTMLAudio indisponível")
      return false
    }
  }

  async playTestTone() {
    const ctx = await this.ensurePlaybackContext()
    if (!ctx || !ctx.destination) {
      this.setAudioState("Web Audio indisponível")
      return false
    }
    if (this.soundMuted) return false
    const now = Number.isFinite(ctx.currentTime) ? ctx.currentTime : 0
    try {
      const oscillator = ctx.createOscillator()
      const gain = ctx.createGain()
      oscillator.type = "sine"
      oscillator.frequency.value = 660
      gain.gain.setValueAtTime(0.0001, now)
      gain.gain.exponentialRampToValueAtTime(Math.max(this.soundVolume, 0.8), now + 0.02)
      gain.gain.exponentialRampToValueAtTime(0.0001, now + 1.15)
      oscillator.connect(gain)
      gain.connect(ctx.destination)
      this.testToneOscillator = oscillator
      this.testToneGain = gain
      oscillator.onended = () => {
        if (this.testToneOscillator === oscillator) this.testToneOscillator = null
        if (this.testToneGain === gain) this.testToneGain = null
        this.setAudioState("tone ended")
      }
      oscillator.start(now)
      oscillator.stop(now + 1.2)
      this.setAudioState("tone started (web audio)")
      return true
    } catch (_) {
      this.stopTestTone()
      this.setAudioState("Web Audio falhou")
      return false
    }
  }

  playHtmlAudioFallback() {
    return this.playNativeTestTone()
  }

  toneWavDataUrl(frequency = 660, duration = 0.25, sampleRate = 8000) {
    const sampleCount = Math.floor(sampleRate * duration)
    const data = new Uint8Array(44 + sampleCount * 2)
    const view = new DataView(data.buffer)
    const write = (offset, value) => [...value].forEach((char, index) => view.setUint8(offset + index, char.charCodeAt(0)))
    write(0, "RIFF")
    view.setUint32(4, 36 + sampleCount * 2, true)
    write(8, "WAVEfmt ")
    view.setUint32(16, 16, true)
    view.setUint16(20, 1, true)
    view.setUint16(22, 1, true)
    view.setUint32(24, sampleRate, true)
    view.setUint32(28, sampleRate * 2, true)
    view.setUint16(32, 2, true)
    view.setUint16(34, 16, true)
    write(36, "data")
    view.setUint32(40, sampleCount * 2, true)
    for (let index = 0; index < sampleCount; index += 1) {
      const sample = Math.sin(2 * Math.PI * frequency * index / sampleRate) * Math.max(this.soundVolume, 0.8) * 32767
      view.setInt16(44 + index * 2, sample, true)
    }
    let binary = ""
    for (let index = 0; index < data.length; index += 0x8000) binary += String.fromCharCode(...data.subarray(index, index + 0x8000))
    return `data:audio/wav;base64,${window.btoa(binary)}`
  }

  stopTestTone() {
    if (this.testToneOscillator) {
      try { this.testToneOscillator.stop() } catch (_) {}
      this.testToneOscillator = null
    }
    if (this.testToneElement) {
      try { this.testToneElement.pause(); this.testToneElement.src = "" } catch (_) {}
      this.testToneElement = null
    }
    this.testToneGain = null
  }

  stopAudioSource() {
    if (this.bufferSource) {
      try { this.bufferSource.stop() } catch (_) {}
      this.bufferSource = null
    }
    this.releaseSpeechElement()
    this.stopTestTone()
  }

  stopSpeaking() {
    this.soundGeneration += 1
    this.stopAudioSource()
  }

  loadMode() {
    let stored = null
    try {
      stored = window.localStorage.getItem("bento-chat-mode")
    } catch (_) {
      stored = null
    }
    if (stored === "smart" || stored === "fast") return stored
    return this.defaultMode()
  }

  defaultMode() {
    if (navigator.userAgentData && typeof navigator.userAgentData.mobile === "boolean" && navigator.userAgentData.mobile) {
      return "fast"
    }
    const userAgent = navigator.userAgent || ""
    if (/Android|iPhone|iPad|iPod|IEMobile|Opera Mini|Mobile/i.test(userAgent)) return "fast"
    if (this.touchCapableDevice()) return "fast"
    return "smart"
  }

  touchCapableDevice() {
    if ((navigator.maxTouchPoints || 0) > 0 || "ontouchstart" in window) return true
    return window.matchMedia && window.matchMedia("(pointer: coarse)").matches
  }

  setMode() {
    this.mode = this.modeTarget.value === "fast" ? "fast" : "smart"
    try {
      window.localStorage.setItem("bento-chat-mode", this.mode)
    } catch (_) {
      return this.mode
    }
    return this.mode
  }

  setLineDisabled(value) {
    this.inputTarget.disabled = value
    const button = this.sendButtonElement
    if (button) button.disabled = value
  }

  send(event) {
    event?.preventDefault?.()
    if (this.uploadingImage) {
      if (!this.covert) this.consoleLine("[worker] aguarde o envio da imagem", "dim")
      return
    }
    let text = ""
    try {
      const raw = this.inputTarget.value
      text = raw.trim()
      if (this.inputTarget.disabled) {
        if (!this.uploadingImage && !this.chatAbortController) {
          // Stale lock with no request in flight — release it and dispatch
          // instead of silently dropping the user's Enter.
          this.setLineDisabled(false)
          this.inputTarget.focus()
          if (!this.covert) this.consoleLine("[worker] linha destravada — enviando…", "dim")
        } else {
          if (!this.covert) this.consoleLine("[worker] linha ocupada — resposta anterior ainda em andamento", "dim")
          return
        }
      }
      if (!text) return
      this.stopSpeaking()
      this.clearAutoLook()
      this.inputTarget.value = ""
      this.inputTarget.focus()
    } catch (_) {
      // A preprocessing throw must never swallow the user's message silently.
      if (!this.covert) this.consoleLine("[worker] falha ao enviar — tente novamente", "err")
      return
    }

    if (text[0] === "/") {
      this.runCommand(text)
      return
    }
    this.postMessage(text)
  }

  postMessage(text) {
    this.stopEyes()
    this.setLineDisabled(true)
    this.attempts = 0
    if (!this.covert) {
      this.showPending("[worker] enviando…")
      this.scrollBottom()
    }

    const controller = new (window.AbortController || AbortController)()
    const timeout = setTimeout(() => controller.abort(), this.requestTimeoutMs || 120000)
    if (this.chatAbortController) {
      try { this.chatAbortController.abort() } catch (_) {}
    }
    this.chatAbortController = controller

    fetch("/v1/chat/completions", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(this.completionsBody(text)),
      signal: controller.signal
    })
      .then(async (response) => {
        if (controller.signal.aborted) return
        if (!response.ok) {
          const payload = await response.json().catch(() => null)
          if (!this.covert) {
            this.hideSyncProgress()
            this.dropPending()
            this.appendLine("err", "", `erro: ${payload?.error?.message || payload?.error || `HTTP ${response.status}`}`)
          }
          return
        }
        this.clearPendingImage()
        this.reconcile()
      })
      .catch(() => {
        // Network died under us (screen lock / background) or the upstream
        // stalled past the cap. The server keeps running; repair from the
        // server instead of failing hard.
        if (!this.covert) {
          this.showPending(controller.signal.aborted ? "[worker] demorou demais — reconectando…" : "[worker] reconectando…")
        }
        this.scheduleReconcile(400)
      })
      .finally(() => {
        clearTimeout(timeout)
        if (this.chatAbortController === controller) {
          this.chatAbortController = null
          this.setLineDisabled(false)
          this.inputTarget.focus()
        }
      })
  }

  // Request body for the completion POST; an attached image travels as an
  // image_id the server resolves into the multimodal payload.
  //
    // max_tokens must match BentoChatController::DEFAULT_MAX_TOKENS (50_000).
    // Raised 2026-10-02 with the card, from 24_000: the browser sends its own
    // value, so this literal — not the server ceiling — is what actually bounded
    // how much Bento could say, which is why raising the CONTEXT size to 64k
    // changed nothing about replies being cut off mid-answer. A ceiling is not a
    // cost: the engine stops on its own, so a higher number buys headroom only.
    // This engine is a *reasoning* model and spends budget on reasoning_content
    // before emitting any visible content, so a small ceiling returns a
    // successful response with empty content — which reaches the console as
    // "Bento went quiet". Measured: at 1_600 every reply came back
    // finish_reason: "length" and BentoPromptJob#retry_with_more_budget re-asked
    // at 24_000, which made one message take ~20 minutes. At 2_000 the model
    // spent the whole allowance on reasoning and returned content:"" after 110s.
    //
    // 48k is the card, not this number — this is an output budget and the two do
    // not compete. 127 of 959 stored answers carry >4000 chars of reasoning and
    // the longest reply ever stored is 27_597 chars, so a 24k default with a 32k
    // ceiling gives her room to think without truncating a real answer. It is a
    // ceiling, not a cost: measured p50 reply is 281 tokens, so an ordinary
    // message costs nothing extra.
    completionsBody(text) {
      const body = {
        model: "bento-mvp",
        mode: this.mode,
        messages: [{ role: "user", content: text }],
        max_tokens: 50000,
        temperature: 0.85
      }
    const pending = this.pendingImage
    if (pending) {
      body.image_id = pending.id
    }
    return body
  }

  runCommand(text) {
    const [command, ...args] = text.split(/\s+/)
    switch (command) {
      case "/share":
        this.shareOrSearch(args.join(" "))
        break
      case "/files":
        this.listFiles()
        break
      case "/som":
        this.verifyAudio()
        break
      case "/olhar":
        this.captureEyesFrame()
        break
      case "/memoria":
        this.setMemoryMode(args[0])
        break
      case "/status":
        this.fetchStatus()
        break
      default:
        this.consoleLine(`comando desconhecido: ${command}`, "err")
    }
  }

  // Memory-mode toggle: /memoria shows the current mode, /memoria static|living|hybrid switches it.
  async setMemoryMode(mode) {
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content || ""
    const controller = new (window.AbortController || AbortController)()
    const timeout = setTimeout(() => controller.abort(), this.requestTimeoutMs || 120000)
    try {
      const isSet = mode !== undefined
      const response = await fetch("/v1/chat/memory-mode", {
        method: isSet ? "POST" : "GET",
        headers: { "Content-Type": "application/json", "X-CSRF-Token": csrf },
        body: isSet ? JSON.stringify({ mode }) : undefined,
        signal: controller.signal
      })
      const payload = await response.json().catch(() => null)
      if (!response.ok) {
        const message = payload?.error?.message || `HTTP ${response.status}`
        if (!this.covert) this.consoleLine(`[memoria] ${message}`, "err")
        return
      }
      if (!this.covert) this.consoleLine(`[memoria] modo atual: ${payload?.mode || "?"}`, "out")
    } catch (_) {
      if (!this.covert) this.consoleLine("[memoria] sem conexão", "err")
    } finally {
      clearTimeout(timeout)
    }
  }

  // Terminal status: prints the same runtime snapshot the top bar is built
  // from, so the operator can check it without a reload.
  async fetchStatus() {
    const controller = new (window.AbortController || AbortController)()
    const timeout = setTimeout(() => controller.abort(), this.requestTimeoutMs || 120000)
    try {
      const response = await fetch("/v1/chat/status", { signal: controller.signal })
      const payload = await response.json().catch(() => null)
      if (!response.ok || !payload) {
        if (!this.covert) this.consoleLine(`[status] HTTP ${response.status}`, "err")
        return
      }
      const chain = Array.isArray(payload.upstream)
        ? payload.upstream.map((u) => `${u.model}@${u.host} (${u.up ? "up" : "down"})`).join(", ")
        : String(payload.upstream || "—")
      if (!this.covert) {
        this.consoleLine(`[status] build ${payload.build} · ${payload.business} · upstream ${payload.up || "?"} · ${payload.pending} na fila`, "out")
        const selfNotes = payload.self_notes && payload.self_notes.count
          ? ` · crenças ${payload.self_notes.count} (${payload.self_notes.bytes} B)`
          : ""
        this.consoleLine(`[status] ${chain} · stt ${payload.stt ? "on" : "off"} · tts ${payload.tts ? "on" : "off"}${selfNotes}`, "out")
      }
      const missing = Array.isArray(payload.missing) ? payload.missing : []
      if (missing.length > 0 && !this.covert) {
        this.consoleLine(`[status] fora: ${missing.join(", ")}`, "err")
      }
    } catch (_) {
      if (!this.covert) this.consoleLine("[status] sem conexão", "err")
    } finally {
      clearTimeout(timeout)
    }
  }

  async toggleCamera() {
    if (this.cameraPending) {
      this.stopCamera()
      return
    }
    if (this.cameraStream) {
      this.stopCamera()
      return
    }
    if (this.eyesEnabled || this.eyesPending) this.stopEyes()
    if (!navigator.mediaDevices?.getUserMedia) {
      if (!this.covert) this.consoleLine("[camera] câmera não suportada neste navegador", "err")
      return
    }

    const generation = ++this.cameraGeneration
    this.cameraPending = true
    this.setActionState(this.cameraTarget, "loading")
    try {
      // Cap the permission prompt so a hung getUserMedia cannot leave the
      // camera action on "loading" and the pending flag wedged forever.
      const stream = await Promise.race([
        navigator.mediaDevices.getUserMedia({
          video: { facingMode: "user" },
          audio: false
        }),
        new Promise((_, reject) => setTimeout(() => reject(new Error("getUserMedia timed out")), this.requestTimeoutMs || 20000))
      ])
      if (generation !== this.cameraGeneration) {
        stream.getTracks().forEach((track) => track.stop())
        return
      }
      this.cameraStream = stream
      this.cameraPreviewTarget.srcObject = stream
      await this.cameraPreviewTarget.play()
      if (generation !== this.cameraGeneration) {
        stream.getTracks().forEach((track) => track.stop())
        return
      }
      this.cameraPanelTarget.hidden = false
      this.cameraSnapshotTarget.hidden = false
      this.setCameraActive(true)
    } catch (error) {
      if (generation === this.cameraGeneration) {
        this.stopCamera()
        const reason = error?.name === "NotAllowedError" ? "permissão negada" : "câmera indisponível"
        if (!this.covert) this.consoleLine(`[camera] ${reason}`, "err")
      }
    } finally {
      if (generation === this.cameraGeneration) this.cameraPending = false
    }
  }

  stopCamera() {
    this.cameraGeneration += 1
    this.cameraPending = false
    this.autoLookEnabled = false
    this.lookRequestActive = false
    this.clearAutoLook()
    if (this.autoLookTarget) this.autoLookTarget.checked = false
    if (this.cameraStream) {
      this.cameraStream.getTracks().forEach((track) => track.stop())
      this.cameraStream = null
    }
    if (this.cameraPreviewTarget) this.cameraPreviewTarget.srcObject = null
    if (this.cameraPanelTarget) this.cameraPanelTarget.hidden = true
    if (this.cameraSnapshotTarget) this.cameraSnapshotTarget.hidden = true
    this.setCameraActive(false)
  }

  captureSnapshot() {
    if (!this.cameraStream || !this.cameraPreviewTarget.videoWidth) {
      if (!this.covert) this.consoleLine("[camera] preview não está pronto", "err")
      return
    }
    const canvas = document.createElement("canvas")
    canvas.width = this.cameraPreviewTarget.videoWidth
    canvas.height = this.cameraPreviewTarget.videoHeight
    canvas.getContext("2d").drawImage(this.cameraPreviewTarget, 0, 0)
    canvas.toBlob((blob) => {
      if (!blob) {
        if (!this.covert) this.consoleLine("[camera] não foi possível capturar", "err")
        return
      }
      const file = new File([blob], `camera-${Date.now()}.jpg`, { type: "image/jpeg" })
      this.attachImage(file, () => {
        if (!this.lookRequestActive) return
        this.inputTarget.value = "O que você está vendo?"
        this.inputTarget.focus()
        this.lookRequestActive = false
      })
    }, "image/jpeg", 0.85)
  }

  setCameraActive(active) {
    if (!this.cameraTarget) return
    this.setActionState(this.cameraTarget, active ? "active" : "idle")
    this.cameraTarget.classList.toggle("active", active)
    this.cameraTarget.setAttribute("aria-pressed", active ? "true" : "false")
    this.cameraTarget.title = active ? "desligar câmera" : "ligar câmera"
  }

  async requestLook() {
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content || ""
    let state = "success"
    this.setActionState(this.lookRequestTarget, "loading")
    const controller = new (window.AbortController || AbortController)()
    const timeout = setTimeout(() => controller.abort(), this.requestTimeoutMs || 120000)
    try {
      const response = await fetch("/v1/chat/look", {
        method: "POST",
        headers: { "Content-Type": "application/json", "X-CSRF-Token": csrf },
        body: JSON.stringify({ event: "look_requested", interval_seconds: this.autoLookSeconds }),
        signal: controller.signal
      })
      if (!response.ok) {
        state = "error"
        if (!this.covert) this.consoleLine(`[camera] look indisponível (HTTP ${response.status})`, "err")
        return
      }
      this.lookRequestActive = true
      if (!this.cameraStream) await this.toggleCamera()
      if (this.cameraStream) this.captureSnapshot()
      else this.lookRequestActive = false
    } catch (_) {
      state = "error"
      this.lookRequestActive = false
      if (!this.covert) this.consoleLine("[camera] look indisponível (sem conexão)", "err")
    } finally {
      clearTimeout(timeout)
      this.setActionState(this.lookRequestTarget, state)
    }
  }

  toggleAutoLook() {
    if (!this.autoLookTarget.checked) {
      this.autoLookEnabled = false
      this.clearAutoLook()
      return
    }
    if (!this.cameraStream) {
      this.autoLookTarget.checked = false
      if (!this.covert) this.consoleLine("[camera] ative a câmera antes do Auto-look", "err")
      return
    }
    const interval = Number(this.autoLookIntervalTarget.value)
    if (!Number.isInteger(interval) || interval < 30 || interval > 3600) {
      this.autoLookTarget.checked = false
      if (!this.covert) this.consoleLine("[camera] intervalo do Auto-look deve estar entre 30 e 3600s", "err")
      return
    }
    this.autoLookEnabled = true
    this.autoLookSeconds = interval
    this.scheduleAutoLook()
  }

  scheduleAutoLook() {
    this.clearAutoLookTimers()
    if (!this.autoLookEnabled || !this.cameraStream) return
    let remaining = this.autoLookSeconds
    this.setLookCountdown(remaining)
    this.autoLookCountdownTimer = setInterval(() => {
      remaining -= 1
      this.setLookCountdown(remaining)
    }, 1000)
    this.autoLookTimer = setTimeout(() => {
      this.captureSnapshot()
      this.scheduleAutoLook()
    }, this.autoLookSeconds * 1000)
  }

  clearAutoLookTimers() {
    if (this.autoLookTimer) clearTimeout(this.autoLookTimer)
    if (this.autoLookCountdownTimer) clearInterval(this.autoLookCountdownTimer)
    this.autoLookTimer = null
    this.autoLookCountdownTimer = null
    if (this.lookCountdownTarget) this.lookCountdownTarget.hidden = true
  }

  clearAutoLook() {
    this.clearAutoLookTimers()
    this.autoLookEnabled = false
    if (this.autoLookTarget) this.autoLookTarget.checked = false
  }

  setLookCountdown(seconds) {
    if (!this.lookCountdownTarget) return
    this.lookCountdownTarget.textContent = `próximo look: ${Math.max(0, seconds)}s`
    this.lookCountdownTarget.hidden = false
  }

  // --- vision (📎) -------------------------------------------------------

  // Paste an image straight from the clipboard (screenshot, printed page) —
  // no save-to-file first: it rides the same durable /v1/chat/files →
  // image_id path as the 📎 picker.
  handlePaste(event) {
    const items = event.clipboardData && event.clipboardData.items
    if (!items) return
    let imageItem = null
    for (const item of items) {
      if (item.kind === "file" && item.type.startsWith("image/")) {
        imageItem = item
        break
      }
    }
    if (!imageItem) return
    event.preventDefault()
    const file = imageItem.getAsFile()
    if (!file) return
    const fallback = `paste-${Date.now()}.png`
    const named = file.name ? file : new File([file], fallback, { type: file.type })
    this.attachImage(named)
  }

  pickImageToAttach() {
    const picker = document.createElement("input")
    picker.type = "file"
    picker.accept = "image/*"
    picker.style.display = "none"
    picker.addEventListener("change", () => {
      const file = picker.files && picker.files[0]
      picker.remove()
      if (file) this.attachImage(file)
    })
    document.body.appendChild(picker)
    picker.click()
  }

  finishImageUpload() {
    this.uploadingImage = false
    this.setActionState(this.attachTarget, "idle")
    this.setLineDisabled(false)
    this.inputTarget.focus()
  }

  clearPendingImage() {
    this.pendingImage = null
    const btn = this.attachTarget
    if (btn) btn.classList.remove("has-image")
  }

  attachImage(file, onUploaded = () => {}) {
    if (this.uploadingImage) return
    this.uploadingImage = true
    this.setActionState(this.attachTarget, "loading")
    this.setLineDisabled(true)
    this.downscaleImage(file).then((downscaled) => {
      if (!downscaled) {
        if (!this.covert) this.consoleLine("não foi possível ler a imagem", "err")
        this.finishImageUpload()
        return
      }
      if (!this.covert) this.consoleLine("[worker] anexando imagem…")
      const form = new FormData()
      form.append("file", downscaled.blob, downscaled.name)
      form.append("name", downscaled.name)
      const csrf = document.querySelector('meta[name="csrf-token"]')?.content || ""
      const uploadController = new (window.AbortController || AbortController)()
      const uploadTimeout = setTimeout(() => uploadController.abort(), this.requestTimeoutMs || 120000)
      fetch("/v1/chat/files", {
        method: "POST",
        headers: { "X-CSRF-Token": csrf },
        body: form,
        signal: uploadController.signal
      })
        .then(async (response) => {
          if (uploadController.signal.aborted) return
          const payload = await response.json().catch(() => null)
          if (!response.ok) {
            if (!this.covert) this.consoleLine(`erro ao anexar imagem (HTTP ${response.status})`, "err")
            this.finishImageUpload()
            return
          }
          this.pendingImage = { id: payload.id, name: payload.name }
          onUploaded()
          const btn = this.attachTarget
          if (btn) btn.classList.add("has-image")
          if (!this.covert) this.consoleLine(`imagem anexada: ${payload.name} — digite e Enter para enviar`)
          this.finishImageUpload()
        })
        .catch(() => {
          if (!this.covert) {
            this.consoleLine(uploadController.signal.aborted ? "anexo cancelado (demorou demais)" : "erro ao anexar imagem (sem conexão)", "err")
          }
          this.finishImageUpload()
        })
        .finally(() => {
          clearTimeout(uploadTimeout)
        })
    })
  }

  // Client-side downscale, mirroring the road page: cap the longest side at
  // 1280px and re-encode as JPEG so a phone photo fits the 2MB vision cap.
  downscaleImage(file) {
    return new Promise((resolve) => {
      const reader = new FileReader()
      reader.onerror = () => resolve(null)
      reader.onload = () => {
        const img = new Image()
        img.onerror = () => resolve(null)
        img.onload = () => {
          const MAX = 1280
          const scale = Math.min(1, MAX / Math.max(img.width, img.height))
          const width = Math.max(1, Math.round(img.width * scale))
          const height = Math.max(1, Math.round(img.height * scale))
          const canvas = document.createElement("canvas")
          canvas.width = width
          canvas.height = height
          canvas.getContext("2d").drawImage(img, 0, 0, width, height)
          canvas.toBlob((blob) => {
            if (!blob) {
              resolve(null)
              return
            }
            resolve({ blob, name: file.name.replace(/\.[^.]+$/, "") + ".jpg" })
          }, "image/jpeg", 0.85)
        }
        img.src = reader.result
      }
      reader.readAsDataURL(file)
    })
  }

  // --- eyes (👀) ---------------------------------------------------------
  // Bento-eyes Phase 1: opt-in "vigília" that quietly samples the camera
  // locally. getUserMedia is video-ONLY. Frames are never recorded (no
  // reducer/encoder is ever constructed) and never leave the device unless
  // the user explicitly asks: /olhar sends the latest sampled frame through
  // the existing durable /v1/chat/files → image_id flow (attachImage →
  // pendingImage). A lightweight scene-change diff runs purely in the tab.
  // The camera stream is exclusive: eyes yield to Call, House Listening, and
  // the camera panel, and a normal chat submission (postMessage) ends the
  // vigília through stopEyes (stream/timer/frame cleanup).

  loadEyesInterval() {
    try {
      const value = Number(window.localStorage.getItem("bento-eyes-interval"))
      return Number.isInteger(value) && value >= 3 && value <= 30 ? value : 5
    } catch (_) {
      return 5
    }
  }

  setEyesInterval() {
    const value = Number(this.eyesIntervalTarget?.value)
    if (!Number.isInteger(value) || value < 3 || value > 30) {
      if (this.eyesIntervalTarget) this.eyesIntervalTarget.value = String(this.eyesInterval)
      if (!this.covert) this.consoleLine("[olhar] intervalo deve estar entre 3 e 30s", "err")
      return false
    }
    this.eyesInterval = value
    try {
      window.localStorage.setItem("bento-eyes-interval", String(value))
    } catch (_) {}
    if (this.eyesEnabled) this.scheduleEyesSample()
    this.setEyesState()
    return true
  }

  toggleEyes() {
    if (this.eyesEnabled || this.eyesPending) this.stopEyes()
    else this.startEyes()
  }

  async startEyes() {
    if (this.eyesEnabled || this.eyesPending) return false
    if (this.callActive) {
      if (!this.covert) this.consoleLine("[olhar] encerre a chamada antes da vigília", "err")
      return false
    }
    if (this.houseListeningActive) {
      if (!this.covert) this.consoleLine("[olhar] desligue a escuta local antes da vigília", "err")
      return false
    }
    if (this.cameraStream || this.cameraPending || this.recorder || this.recordingPending) {
      if (!this.covert) this.consoleLine("[olhar] desligue a câmera/gravação antes da vigília", "err")
      return false
    }
    if (!navigator.mediaDevices?.getUserMedia) {
      if (!this.covert) this.consoleLine("[olhar] câmera não suportada neste navegador", "err")
      return false
    }

    const generation = ++this.eyesGeneration
    this.eyesPending = true
    this.setActionState(this.eyesToggleTarget, "loading")
    try {
      const stream = await navigator.mediaDevices.getUserMedia({ video: true, audio: false })
      if (generation !== this.eyesGeneration) {
        stream.getTracks().forEach((track) => track.stop())
        return false
      }
      this.eyesStream = stream
      this.eyesVideo = document.createElement("video")
      this.eyesVideo.muted = true
      this.eyesVideo.playsInline = true
      this.eyesVideo.srcObject = stream
      await this.eyesVideo.play().catch(() => {})
      if (generation !== this.eyesGeneration) return false
      this.eyesEnabled = true
      this.eyesBaseline = null
      this.eyesFrameCanvas = null
      this.eyesLatestFrameBlob = null
      this.eyesImageId = null
      this.eyesLastSampledAt = null
      this.eyesSampleCount = 0
      this.eyesChangesCount = 0
      this.eyesReportInFlight = false
      this.eyesReportLastAt = null
      this.eyesReportCount = 0
      this.eyesReportLimitNotified = false
      if (this.eyesReportEnabled) this.setEyesReportState()
      if (!this.covert) {
        this.consoleLine(this.eyesReportEnabled
          ? `[olhar] consentimento concedido — amostragem local a cada ${this.eyesInterval}s; ENVIO AUTOMÁTICO LIGADO (mín. 30s, limite ${this.eyesReportCap})`
          : `[olhar] consentimento concedido — amostragem local a cada ${this.eyesInterval}s; nada é gravado nem enviado até você pedir (/olhar)`)
      }
      this.scheduleEyesSample()
      this.setEyesState()
      return true
    } catch (_) {
      if (generation === this.eyesGeneration) {
        this.stopEyes()
        if (!this.covert) this.consoleLine("[olhar] permissão de câmera negada ou indisponível", "err")
      }
      return false
    } finally {
      if (generation === this.eyesGeneration) this.eyesPending = false
      this.setActionState(this.eyesToggleTarget, this.eyesEnabled ? "active" : "idle")
    }
  }

  scheduleEyesSample() {
    if (this.eyesTimer) clearInterval(this.eyesTimer)
    this.eyesTimer = null
    if (!this.eyesEnabled) return
    const seconds = Math.max(3, Math.min(30, Number.isInteger(this.eyesInterval) ? this.eyesInterval : 5))
    this.eyesTimer = setInterval(() => this.runEyesSample(), seconds * 1000)
    this.runEyesSample()
  }

  async runEyesSample() {
    if (!this.eyesEnabled || !this.eyesVideo) return
    if (document.hidden || this.eyesVideo.readyState < 2 || !this.eyesVideo.videoWidth) {
      this.setEyesState()
      return
    }
    const canvas = this.eyesFrameCanvas || document.createElement("canvas")
    canvas.width = this.eyesVideo.videoWidth
    canvas.height = this.eyesVideo.videoHeight
    const context = canvas.getContext("2d", { willReadFrequently: true })
    context.drawImage(this.eyesVideo, 0, 0)
    this.eyesSampleCount += 1
    this.eyesLastSampledAt = new Date().toTimeString().slice(0, 8)
    const luminance = this.eyesLuminance(context, canvas.width, canvas.height)
    if (this.eyesBaseline === null) {
      this.eyesBaseline = luminance
      this.eyesFrameCanvas = canvas
      this.eyesLatestFrameBlob = await this.eyesFrameBlob(canvas)
      this.setEyesState()
      return
    }
    const diff = this.eyesDiff(this.eyesBaseline, luminance)
    if (diff >= this.eyesThreshold) {
      this.eyesChangesCount += 1
      this.eyesBaseline = luminance
      this.eyesFrameCanvas = canvas
      this.eyesLatestFrameBlob = await this.eyesFrameBlob(canvas)
      if (!this.covert) this.consoleLine(`[olhar] mudança de cena detectada (dif ${diff.toFixed(3)}) — frame local ${this.eyesSampleCount}`)
      if (this.eyesReportEnabled) this.reportEyesChange()
    } else {
      this.eyesBaseline = this.eyesBlend(this.eyesBaseline, luminance, 0.08)
    }
    this.setEyesState()
  }

  eyesLuminance(context, width, height) {
    const STEP = Math.max(8, Math.floor(Math.min(width, height) / 32))
    const data = context.getImageData(0, 0, width, height).data
    const cols = Math.ceil(width / STEP)
    const rows = Math.ceil(height / STEP)
    const out = new Float32Array(cols * rows)
    for (let row = 0; row < rows; row++) {
      for (let col = 0; col < cols; col++) {
        const i = (row * STEP * width + col * STEP) * 4
        out[row * cols + col] = 0.2126 * data[i] + 0.7152 * data[i + 1] + 0.0722 * data[i + 2]
      }
    }
    return out
  }

  eyesDiff(a, b) {
    if (!a || !b || a.length !== b.length) return 1
    let sum = 0
    for (let i = 0; i < a.length; i++) sum += Math.abs(a[i] - b[i])
    return sum / a.length / 255
  }

  eyesBlend(base, next, alpha) {
    const out = new Float32Array(base.length)
    for (let i = 0; i < base.length; i++) out[i] = base[i] * (1 - alpha) + next[i] * alpha
    return out
  }

  eyesFrameBlob(canvas) {
    return new Promise((resolve) => {
      canvas.toBlob((blob) => {
        if (!blob) {
          resolve(null)
          return
        }
        resolve(new File([blob], `olhar-${Date.now()}.jpg`, { type: "image/jpeg" }))
      }, "image/jpeg", 0.7)
    })
  }

  stopEyes() {
    this.eyesGeneration += 1
    this.eyesEnabled = false
    this.eyesPending = false
    if (this.eyesTimer) clearInterval(this.eyesTimer)
    this.eyesTimer = null
    this.eyesBaseline = null
    this.eyesFrameCanvas = null
    this.eyesLatestFrameBlob = null
    this.eyesImageId = null
    this.eyesLastSampledAt = null
    this.eyesSampleCount = 0
    this.eyesChangesCount = 0
    this.eyesReportInFlight = false
    this.eyesReportLastAt = null
    this.eyesReportCount = 0
    if (this.eyesVideo) {
      try { this.eyesVideo.pause() } catch (_) {}
      try { this.eyesVideo.srcObject = null } catch (_) {}
      this.eyesVideo = null
    }
    if (this.eyesStream) {
      try {
        this.eyesStream.getTracks().forEach((track) => {
          try { track.stop() } catch (_) {}
        })
      } catch (_) {}
      this.eyesStream = null
    }
    this.setEyesState()
  }

  setEyesState() {
    const active = this.eyesEnabled
    if (this.eyesToggleTarget) {
      this.eyesToggleTarget.classList.toggle("active", active)
      this.eyesToggleTarget.setAttribute("aria-pressed", active ? "true" : "false")
      this.eyesToggleTarget.setAttribute("aria-label", active ? "desativar vigilância local" : "ativar vigilância local")
      this.eyesToggleTarget.title = active ? "desativar vigilância local" : "ativar vigilância local"
    }
    if (this.eyesStateTarget) {
      this.eyesStateTarget.textContent = active ? `vigília a cada ${this.eyesInterval}s` : "off"
    }
    if (this.eyesIndicatorTarget) {
      if (!active) {
        this.eyesIndicatorTarget.hidden = true
        this.eyesIndicatorTarget.textContent = ""
      } else {
        const last = this.eyesLastSampledAt ? `última ${this.eyesLastSampledAt}` : "aguardando 1º frame"
        const changes = this.eyesChangesCount ? ` · ${this.eyesChangesCount} mudanças` : ""
        const auto = this.eyesReportEnabled ? ` · automático: ${this.eyesReportCount}/${this.eyesReportCap}` : ""
        this.eyesIndicatorTarget.hidden = false
        this.eyesIndicatorTarget.textContent = `👀 amostrando a cada ${this.eyesInterval}s · ${last}${changes}${auto}`
      }
    }
    this.setEyesReportState()
  }

  async captureEyesFrame() {
    if (!this.eyesEnabled || !this.eyesLatestFrameBlob) {
      if (!this.covert) this.consoleLine("[olhar] a vigília ainda não capturou um frame — ative a vigilância antes", "err")
      return null
    }
    this.eyesImageId = null
    this.attachImage(this.eyesLatestFrameBlob)
    if (!this.covert) this.consoleLine("[olhar] enviando o último frame pelo fluxo durável (image_id)")
    return this.eyesLatestFrameBlob
  }

  // --- eyes: automatic scene-change forwarding (opt-in) -------------------
  // Strictly separate consent from the /olhar manual flow. When enabled, a
  // detected change uploads the freshest frame through the SAME durable
  // /v1/chat/files -> image_id path and delivers it to Bento with a short
  // observation message. Default OFF; throttled to one report every 30s with
  // a 25-per-session cap so the local model is never flooded. Auto reports
  // deliberately do NOT stop the vigil (a manual postMessage still does).
  eyesReportFloorMs = 30000
  eyesReportCap = 25

  loadEyesReport() {
    try {
      return window.localStorage.getItem("bento-eyes-report") === "1"
    } catch (_) {
      return false
    }
  }

  toggleEyesReport() {
    this.eyesReportEnabled = !this.eyesReportEnabled
    this.setEyesReportState()
    try {
      window.localStorage.setItem("bento-eyes-report", this.eyesReportEnabled ? "1" : "0")
    } catch (_) {}
    if (!this.covert) {
      this.consoleLine(this.eyesReportEnabled
        ? "[vigília] consentimento de envio automático LIGADO — mudanças de cena irão ao Bento (mín. 30s)"
        : "[vigília] envio automático desligado — frames só saem por /olhar")
    }
    return this.eyesReportEnabled
  }

  setEyesReportState() {
    if (this.eyesReportTarget) {
      this.eyesReportTarget.checked = this.eyesReportEnabled
      this.eyesReportTarget.setAttribute("aria-pressed", this.eyesReportEnabled ? "true" : "false")
      this.eyesReportTarget.title = this.eyesReportEnabled
        ? "desligar envio automático de mudanças de cena"
        : "ligar envio automático de mudanças de cena (consentimento explícito)"
    }
  }

  // Bounded by the 30s floor, the in-flight dedupe, and the session cap.
  async reportEyesChange() {
    if (!this.eyesEnabled || !this.eyesReportEnabled) return false
    if (this.eyesReportInFlight) return false
    const now = Date.now()
    if (this.eyesReportLastAt && now - this.eyesReportLastAt < this.eyesReportFloorMs) return false
    if (this.eyesReportCount >= this.eyesReportCap) {
      if (!this.eyesReportLimitNotified) {
        this.eyesReportLimitNotified = true
        if (!this.covert) this.consoleLine(`[vigília] limite de ${this.eyesReportCap} envios automáticos desta sessão atingido — desligue o envio automático ou reinicie a vigília`, "err")
      }
      return false
    }
    const blob = this.eyesLatestFrameBlob
    if (!blob) return false
    this.eyesReportInFlight = true
    try {
      const uploaded = await this.uploadEyesImage(blob)
      if (!uploaded) return false
      this.eyesReportLastAt = Date.now()
      this.eyesReportCount += 1
      const delivered = await this.postEyesReport(uploaded.id)
      if (delivered && !this.covert) {
        this.consoleLine(`[vigília] mudança enviada ao Bento (${this.eyesReportCount}) — frame ${uploaded.name}`)
      }
      return delivered
    } finally {
      this.eyesReportInFlight = false
    }
  }

  // Quiet durable upload: same /v1/chat/files path and downscale policy as
  // attachImage, but it never touches pendingImage, the input, or the line
  // state, so the vigil can keep sampling while the upload runs.
  async uploadEyesImage(blob) {
    const file = new File([blob], `vigilia-${Date.now()}.jpg`, { type: "image/jpeg" })
    const downscaled = await this.downscaleImage(file)
    if (!downscaled) return null
    const form = new FormData()
    form.append("file", downscaled.blob, downscaled.name)
    form.append("name", downscaled.name)
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content || ""
    const controller = new (window.AbortController || AbortController)()
    const timeout = setTimeout(() => controller.abort(), this.requestTimeoutMs || 120000)
    try {
      const response = await fetch("/v1/chat/files", {
        method: "POST",
        headers: { "X-CSRF-Token": csrf },
        body: form,
        signal: controller.signal
      })
      const payload = await response.json().catch(() => null)
      if (!response.ok) return null
      return { id: payload.id, name: payload.name }
    } catch (_) {
      return null
    } finally {
      clearTimeout(timeout)
    }
  }

  postEyesReport(imageId) {
    const controller = new (window.AbortController || AbortController)()
    const timeout = setTimeout(() => controller.abort(), this.requestTimeoutMs || 120000)
    return fetch("/v1/chat/completions", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        model: "bento-mvp",
        mode: this.mode,
        messages: [{ role: "user", content: "👁 [vigília] uma mudança de cena foi detectada — dê uma olhada e comente o que você vê. Não aguarde instrução: observe agora." }],
        max_tokens: 120,
        temperature: 0.4,
        image_id: imageId
      }),
      signal: controller.signal
    })
      .then((response) => response.ok)
      .catch(() => false)
      .finally(() => clearTimeout(timeout))
  }

  // --- file sharing tool -------------------------------------------------

  // /share with a wildcard term searches already-shared files by name or note
  // (/share *termo*); with a plain name it keeps picking a file to share.
  shareOrSearch(term) {
    const wildcard = term.match(/^\*(.*)\*$/)
    if (wildcard && wildcard[1].trim()) this.searchFiles(wildcard[1].trim())
    else this.pickFileToShare(term || undefined)
  }

  async searchFiles(term) {
    const controller = new (window.AbortController || AbortController)()
    const timeout = setTimeout(() => controller.abort(), this.requestTimeoutMs || 120000)
    try {
      const response = await fetch(`/v1/chat/files?q=${encodeURIComponent(term)}`, { signal: controller.signal })
      if (!response.ok) {
        this.consoleLine(`erro ao buscar arquivos (HTTP ${response.status})`, "err")
        return
      }
      const rows = await response.json()
      if (!rows.length) {
        this.consoleLine(`nenhum arquivo corresponde a “${term}”. Use /share para compartilhar.`, "dim")
        return
      }
      rows.forEach((row) => {
        const note = row.note ? `  — ${row.note}` : ""
        const line = this.consoleLine(`drw-r--r--  ${row.name}  (${row.byte_size ?? "?"} B)${note}`)
        if (line) {
          line.dataset.downloadUrl = `/v1/chat/files/${row.id}/download`
          line.dataset.bentoRole = "file"
          line.classList.add("file")
        }
      })
      this.consoleLine(`clique em um arquivo para baixar (${rows.length} resultado${rows.length === 1 ? "" : "s"})`, "dim")
    } catch (_) {
      this.consoleLine("erro ao buscar arquivos (sem conexão)", "err")
    } finally {
      clearTimeout(timeout)
    }
  }

  pickFileToShare(name) {
    const picker = document.createElement("input")
    picker.type = "file"
    picker.style.display = "none"
    picker.addEventListener("change", () => {
      const file = picker.files && picker.files[0]
      picker.remove()
      if (file) this.uploadFile(file, name || file.name)
    })
    document.body.appendChild(picker)
    picker.click()
  }

  async uploadFile(file, name) {
    const form = new FormData()
    form.append("file", file)
    form.append("name", name)
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content || ""
    const controller = new (window.AbortController || AbortController)()
    const timeout = setTimeout(() => controller.abort(), this.requestTimeoutMs || 120000)
    try {
      const response = await fetch("/v1/chat/files", {
        method: "POST",
        headers: { "X-CSRF-Token": csrf },
        body: form,
        signal: controller.signal
      })
      const payload = await response.json().catch(() => null)
      if (!response.ok) {
        this.consoleLine(`erro ao compartilhar (HTTP ${response.status})`, "err")
        return
      }
      this.consoleLine(`compartilhado: ${payload?.name || name} (${file.size} B)`)
    } catch (_) {
      this.consoleLine("erro ao compartilhar (sem conexão)", "err")
    } finally {
      clearTimeout(timeout)
    }
  }

  async listFiles() {
    const controller = new (window.AbortController || AbortController)()
    const timeout = setTimeout(() => controller.abort(), this.requestTimeoutMs || 120000)
    try {
      const response = await fetch("/v1/chat/files", { signal: controller.signal })
      if (!response.ok) {
        this.consoleLine(`erro ao listar arquivos (HTTP ${response.status})`, "err")
        return
      }
      const rows = await response.json()
      if (!rows.length) {
        this.consoleLine("nenhum arquivo compartilhado ainda. Use /share.", "dim")
        return
      }
      rows.forEach((row) => {
        const line = this.consoleLine(`drw-r--r--  ${row.name}  (${row.byte_size ?? "?"} B)`)
        if (line) {
          line.dataset.downloadUrl = `/v1/chat/files/${row.id}/download`
          line.dataset.bentoRole = "file"
          line.classList.add("file")
        }
      })
      this.consoleLine("clique em um arquivo para baixar", "dim")
    } catch (_) {
      this.consoleLine("erro ao listar arquivos (sem conexão)", "err")
    } finally {
      clearTimeout(timeout)
    }
  }

  // --- audio -------------------------------------------------------------

  loadAudioEnabled() {
    try {
      return window.localStorage.getItem("bento-audio-enabled") === "1"
    } catch (_) {
      return false
    }
  }

  setAudioEnabledState() {
    if (this.audioToggleTarget) {
      this.audioToggleTarget.classList.toggle("active", this.audioEnabled)
      this.audioToggleTarget.setAttribute("aria-pressed", this.audioEnabled ? "true" : "false")
      this.audioToggleTarget.title = this.audioEnabled ? "desativar áudio" : "ativar áudio"
    }
    if (this.micTarget) this.micTarget.hidden = !this.stt || (!this.audioEnabled && !this.callActive)
  }

  toggleAudio() {
    this.audioEnabled = !this.audioEnabled
    this.cancelRecording()
    if (!this.audioEnabled) this.stopHouseListening()
    this.setAudioEnabledState()
    try {
      window.localStorage.setItem("bento-audio-enabled", this.audioEnabled ? "1" : "0")
    } catch (_) {
      return this.audioEnabled
    }
    return this.audioEnabled
  }

  async toggleRecording() {
    if (!this.stt || (!this.audioEnabled && !this.callActive)) return
    if (this.houseListeningActive) return
    if (this.recordingPending) {
      this.cancelRecording()
      return
    }
    if (this.recorder) {
      this.stopRecording()
      return
    }
    if (!navigator.mediaDevices?.getUserMedia || !window.MediaRecorder) {
      if (!this.covert) this.consoleLine("[audio] gravação indisponível neste navegador", "err")
      return
    }

    const generation = ++this.recordingGeneration
    this.recordingPending = true
    try {
      // Cap the permission prompt so a hung getUserMedia cannot leave the
      // mic PTT wedged on "recording pending" forever.
      const stream = await Promise.race([
        navigator.mediaDevices.getUserMedia({ audio: true }),
        new Promise((_, reject) => setTimeout(() => reject(new Error("getUserMedia timed out")), this.requestTimeoutMs || 20000))
      ])
      if (generation !== this.recordingGeneration) {
        stream.getTracks().forEach((track) => track.stop())
        return
      }
      this.recordingStream = stream
      const mimeType = ["audio/mp4", "audio/webm;codecs=opus", "audio/webm"].find((type) => window.MediaRecorder.isTypeSupported(type))
      this.recorder = new window.MediaRecorder(stream, mimeType ? { mimeType } : {})
      this.recordingChunks = []
      this.recorder.addEventListener("dataavailable", (event) => {
        if (event.data.size) this.recordingChunks.push(event.data)
      })
      this.recorder.addEventListener("stop", () => this.transcribeRecording())
      this.recorder.start()
      if (this.callActive) this.setCallPhase("recording")
    } catch (error) {
      if (generation === this.recordingGeneration) {
        this.cancelRecording()
        const reason = error?.name === "NotAllowedError" ? "permissão de microfone negada" : "gravação indisponível"
        if (!this.covert) this.consoleLine(`[audio] ${reason}`, "err")
      }
    } finally {
      if (generation === this.recordingGeneration) this.recordingPending = false
    }
  }

  stopRecording() {
    if (!this.recorder) {
      if (this.callActive) this.setCallPhase("listening")
      return
    }
    if (this.stoppingRecording) {
      if (this.callActive) this.setCallPhase("listening")
      return
    }
    this.stoppingRecording = true
    try {
      this.recorder.stop()
    } catch (_) {
      this.recorder = null
      this.recordingChunks = []
      this.stoppingRecording = false
      this.releaseRecordingStream()
    }
    if (this.callActive) this.setCallPhase("listening")
  }

  cancelRecording() {
    this.recordingGeneration += 1
    this.recordingPending = false
    const recorder = this.recorder
    this.recorder = null
    this.recordingChunks = []
    this.stoppingRecording = false
    if (recorder && recorder.state !== "inactive") {
      try {
        recorder.stop()
      } catch (_) {
        this.stoppingRecording = false
      }
    }
    this.releaseRecordingStream()
    if (this.callActive && !this.callMuted) this.setCallPhase("listening")
  }

  async transcribeRecording() {
    const recorder = this.recorder
    const chunks = this.recordingChunks || []
    this.stoppingRecording = false
    this.recorder = null
    this.recordingChunks = []
    this.releaseRecordingStream()
    if (this.callActive) this.setCallPhase("listening")
    if (!recorder || !chunks.length) return

    const blob = new Blob(chunks, { type: recorder.mimeType || "audio/webm" })
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content || ""
    const controller = new (window.AbortController || AbortController)()
    const timeout = setTimeout(() => controller.abort(), this.requestTimeoutMs || 120000)
    try {
      const response = await fetch("/v1/chat/transcribe", {
        method: "POST",
        headers: { "Content-Type": blob.type, "X-CSRF-Token": csrf },
        body: blob,
        signal: controller.signal
      })
      const payload = await response.json().catch(() => null)
      if (!response.ok) {
        if (!this.covert) this.consoleLine(`[audio] erro de transcrição (HTTP ${response.status})`, "err")
        return
      }
      const text = String(payload?.text || "").trim()
      if (!text) {
        if (!this.covert) this.consoleLine("[audio] transcrição vazia", "err")
        return
      }
      const current = this.inputTarget.value.trim()
      this.inputTarget.value = current ? `${current} ${text}` : text
      this.inputTarget.focus()
    } catch (_) {
      if (!this.covert) this.consoleLine("[audio] erro de transcrição (sem conexão)", "err")
    } finally {
      clearTimeout(timeout)
    }
  }

  releaseRecordingStream() {
    if (this.recordingStream) {
      this.recordingStream.getTracks().forEach((track) => track.stop())
      this.recordingStream = null
    }
  }

  verifyAudio() {
    this.speak("Olá, eu sou o Bento. Se você ouviu esta frase, o som está funcionando.", { prompt: "/som" })
  }

  attachFileBlock(row, content) {
    const extracted = this.extractFileBlock(content)
    if (extracted) {
      this.saveDownload(extracted.name, extracted.body)
      this.consoleLine(`arquivo: ${extracted.name} — ${new Blob([extracted.body]).size} bytes`, "out")
    }
    return extracted ? extracted.spoken : content
  }

  extractFileBlock(content) {
    const lines = String(content || "").split("\n")
    const start = lines.findIndex((line) => /^@file:\S+/.test(line.trim()))
    if (start === -1) return null
    const name = lines[start].trim().replace(/^@file:/, "").trim()
    const body = []
    let end = lines.length
    for (let index = start + 1; index < lines.length; index += 1) {
      if (lines[index].trim() === "@fim") { end = index; break }
      body.push(lines[index])
    }
    const spoken = [...lines.slice(0, start), ...lines.slice(end + 1)].join("\n").trim()
    return { name, body: body.join("\n"), spoken: spoken || null }
  }

  saveDownload(name, body) {
    const anchor = document.createElement("a")
    anchor.href = URL.createObjectURL(new Blob([body], { type: "text/plain;charset=utf-8" }))
    anchor.download = name
    document.body.appendChild(anchor)
    anchor.click()
    anchor.remove()
    setTimeout(() => URL.revokeObjectURL(anchor.href), 5000)
  }

  // Reply audio, server-synthesized and played through the AudioContext the
  // first interaction unlocked. Works on every surface — desktop Chromium
  // lists zero speech voices, Android blocks async synthesis — a fetched WAV
  // depends on neither. Only the newest reply jumps the queue.
  async speak(text, options = {}) {
    const controlTarget = options.control === "playResponse" ? this.playResponseTarget : (options.control === "soundTest" ? this.soundTestTarget : null)
    this.setSoundPlaybackState(controlTarget, true)
    if (!this.soundEnabled || this.soundMuted || !text) {
      this.setSoundPlaybackState(controlTarget, false)
      return
    }
    const generation = ++this.soundGeneration
    this.stopAudioSource()
    const controller = new (window.AbortController || AbortController)()
    const timeout = setTimeout(() => controller.abort(), this.requestTimeoutMs || 120000)
    try {
      const response = await fetch(`/v1/chat/speech?text=${encodeURIComponent(text)}`, { signal: controller.signal })
      if (generation !== this.soundGeneration || !this.soundEnabled || this.soundMuted) return
      if (!response.ok) {
        this.setAudioState("TTS local indisponível")
        if (!this.covert) this.consoleLine(`[audio] sem som (HTTP ${response.status})`, "err")
        return
      }
      const blob = await response.blob()
      if (generation !== this.soundGeneration || !this.soundEnabled || this.soundMuted) return
      // Media elements are the output path proven audible on this box, so
      // voice plays through one; the Web Audio decode is only the fallback.
      if (await this.playSpeechMedia(blob, generation)) return
      const buffer = await blob.arrayBuffer()
      const ctx = await this.ensurePlaybackContext()
      if (generation !== this.soundGeneration || !this.soundEnabled || this.soundMuted) return
      if (!ctx) {
        this.setAudioState("toque para liberar o som")
        return
      }
      const audio = await ctx.decodeAudioData(buffer)
      if (generation !== this.soundGeneration || !this.soundEnabled || this.soundMuted) return
      this.stopAudioSource()
      const source = ctx.createBufferSource()
      source.buffer = audio
      if (!this.audioGain) {
        this.audioGain = ctx.createGain()
        this.audioGain.connect(ctx.destination)
      }
      this.audioGain.gain.value = this.soundMuted ? 0 : Math.max(this.soundVolume, 0.35)
      source.connect(this.audioGain)
      this.bufferSource = source
      if (this.callActive) this.setCallPhase("speaking")
      this.setAudioState("som ativo")
      source.onended = () => {
        if (this.bufferSource === source) this.bufferSource = null
        if (this.callActive) this.setCallPhase("listening")
        if (generation === this.soundGeneration) this.setAudioState("som pronto")
      }
      if (generation !== this.soundGeneration || !this.soundEnabled || this.soundMuted) {
        this.stopAudioSource()
        return
      }
      source.start()
    } catch (_) {
      if (generation === this.soundGeneration) this.stopAudioSource()
      this.setAudioState("falha no áudio local")
      if (!this.covert && options.prompt !== "/som") {
        this.consoleLine("[audio] falha ao reproduzir — tente /som", "err")
      }
    } finally {
      clearTimeout(timeout)
      this.setSoundPlaybackState(controlTarget, false)
    }
  }

  async playSpeechMedia(blob, generation) {
    const AudioConstructor = window.Audio || window.HTMLAudioElement
    if (!AudioConstructor) return false
    const url = window.URL.createObjectURL(blob)
    const audio = new AudioConstructor(url)
    audio.volume = this.soundMuted ? 0 : Math.max(this.soundVolume, 0.35)
    this.speechElement = audio
    this.speechUrl = url
    audio.onended = () => {
      this.releaseSpeechElement()
      if (this.callActive) this.setCallPhase("listening")
      if (generation === this.soundGeneration) this.setAudioState("som pronto")
    }
    audio.onerror = () => {
      this.releaseSpeechElement()
      if (generation === this.soundGeneration) this.setAudioState("falha no áudio local")
    }
    if (this.callActive) this.setCallPhase("speaking")
    this.setAudioState("som ativo")
    try {
      await audio.play()
      return true
    } catch (_) {
      // Not a user gesture, or the element cannot decode: release and let the
      // caller fall back to the Web Audio decode path.
      this.releaseSpeechElement()
      return false
    }
  }

  releaseSpeechElement() {
    if (this.speechElement) {
      try { this.speechElement.pause() } catch (_) {}
      this.speechElement = null
    }
    if (this.speechUrl) {
      try { window.URL.revokeObjectURL(this.speechUrl) } catch (_) {}
      this.speechUrl = null
    }
  }

  // --- rendering ---------------------------------------------------------

  consoleLine(text, cls = "", row = undefined) {
    if (this.covert) return undefined
    const line = this.appendLine(cls, "", text, row)
    this.scrollBottom()
    return line
  }

  async reconcile() {
    if (this.reconciling) return false
    const generation = this.historyGeneration
    const controller = new (window.AbortController || AbortController)()
    let reconcileTimeout = null
    this.reconcileAbortController = controller
    this.reconciling = true
    try {
      // Cap the poll so a stalled /v1/chat/messages cannot wedge reconciling
      // forever (stale anti-typing state, permanently hidden pending rows).
      reconcileTimeout = setTimeout(() => controller.abort(), this.requestTimeoutMs || 120000)
      const response = await fetch("/v1/chat/messages", { signal: controller.signal })
      if (!response.ok || controller.signal.aborted || generation !== this.historyGeneration) return false
      const rows = await response.json()
      if (controller.signal.aborted || generation !== this.historyGeneration) return false

      const last = rows[rows.length - 1]
      const orphan = Boolean(last && last.role === "user")

      if (this.covert) {
        // Blank screen, audible replies: the first pass just seeds the id
        // registry (nothing spoken — a full reload must not re-say the last
        // reply); later passes speak assistant rows that are genuinely new.
        if (!this.synced) {
          this.synced = true
          rows.forEach((row) => this.rendered.add(row.id))
          if (orphan && orphan.generation_status !== "failed") {
            this.attempts += 1
            if (this.attempts < this.reconcilePollMax) this.scheduleReconcile(8000)
          }
          return true
        }
        let newAssistant = null
        rows.forEach((row) => {
          if (this.rendered.has(row.id)) return
          this.rendered.add(row.id)
          if (row.role === "assistant") newAssistant = row
        })
        if (orphan && orphan.generation_status !== "failed" && this.attempts < this.reconcilePollMax) {
          this.attempts += 1
          this.scheduleReconcile(8000)
        } else {
          this.attempts = 0
        }
        if (newAssistant && this.soundEnabled && !this.callActive) {
          this.speak(this.attachFileBlock(newAssistant, newAssistant.content))
        }
        if (this.houseListeningActive) this.houseTurnBusy = Boolean(orphan)
        return true
      }

      const { changed, lastNewAssistant } = this.mergeLatestHistory(rows)

      if (orphan) {
        const status = last.generation_status
        if (status === "failed") {
          // The job exhausted its retries upstream; show the real reason
          // instead of leaving the prompt hanging or telling the user to
          // reload into the void.
          this.hideSyncProgress()
          this.dropPending()
          this.appendLine("err", "", `resposta interrompida: ${last.generation_error || "falha na geração"}`)
          this.attempts = 0
          return true
        }
        const stageLabel = status === "running" ? "gerando resposta…" : "na fila do worker…"
        this.showPending(`[worker] ${stageLabel}`)
        const startedAtMs = last.created_at ? new Date(last.created_at).getTime() : null
        this.showSyncProgress(stageLabel, startedAtMs)
        this.attempts += 1
        if (this.attempts < this.reconcilePollMax) {
          this.scheduleReconcile(8000)
        } else {
          this.attempts = 999
          this.dropPending()
          this.hideSyncProgress()
          this.appendLine("dim", "", "o processamento demorou — recarregue a página para continuar")
        }
      } else {
        this.hideSyncProgress()
        this.dropPending()
        this.attempts = 0
      }

      if (lastNewAssistant && this.soundEnabled && !this.callActive) {
        this.speak(this.attachFileBlock(lastNewAssistant, lastNewAssistant.content))
      }
      if (this.houseListeningActive) this.houseTurnBusy = Boolean(orphan)
      this.applyHistoryVisibility()
      if (changed) this.scrollBottom()
      return true
    } catch (_) {
      if (controller.signal.aborted && generation === this.historyGeneration && this.attempts < 999) {
        // The poll stalled (upstream slow); keep the retry loop alive instead
        // of letting an unanswered user row wedge future reconciles.
        this.attempts += 1
        this.scheduleReconcile(8000)
      }
      return false
    } finally {
      clearTimeout(reconcileTimeout)
      if (this.reconcileAbortController === controller) this.reconcileAbortController = null
      this.reconciling = false
    }
  }

  scheduleReconcile(delay) {
    clearTimeout(this.timeout)
    this.timeout = setTimeout(() => {
      if (this.attempts < 999) this.reconcile()
    }, delay)
  }

  syncNow() {
    if (this.reconciling) return false
    this.attempts = 0
    this.reconcile()
    return true
  }

  forceSync() {
    this.syncNow()
  }

  showSyncProgress(label, startedAtMs) {
    if (this.covert) return
    this.syncLabel = label
    if (startedAtMs != null) this.syncStartedAt = startedAtMs
    else if (this.syncStartedAt == null) this.syncStartedAt = Date.now()
    this.updateSyncElapsed()
    if (this.progressBarTarget.hidden) {
      this.progressBarTarget.hidden = false
      this.progressBarTarget.classList.toggle("is-running", label.includes("gerando"))
    }
    clearInterval(this.syncElapsedTimer)
    this.syncElapsedTimer = setInterval(() => this.updateSyncElapsed(), 1000)
  }

  hideSyncProgress() {
    clearInterval(this.syncElapsedTimer)
    this.syncElapsedTimer = null
    this.syncStartedAt = null
    this.syncLabel = null
    if (this.progressBarTarget) {
      if (this.progressTextTarget) this.progressTextTarget.textContent = ""
      this.progressBarTarget.hidden = true
    }
  }

  updateSyncElapsed() {
    if (!this.progressTextTarget || !this.syncStartedAt) return
    const elapsed = Math.max(0, Math.round((Date.now() - this.syncStartedAt) / 1000))
    this.progressTextTarget.textContent = `${this.syncLabel || "…"} · ${elapsed}s`
  }

  renderRow(row) {
    if (row.role === "user") {
      this.appendLine("", `${this.host}:~$ `, row.content, row)
    } else if (row.role === "assistant") {
      String(row.reasoning_content || "")
        .split("\n").map((line) => line.trim()).filter(Boolean)
        .forEach((line) => this.appendLine("dim", "", `[stderr] ${line}`, row))
      this.attachFileBlock(row, row.content)
      const spoken = this.extractFileBlock(row.content)
       const shown = (spoken ? spoken.spoken : row.content) || ""
       this.lastResponseText = shown
       String(shown)

        .split("\n").map((line) => line.trim()).filter(Boolean)
        .forEach((line) => this.appendLine("out", "", `=> ${line}`, row))
    }
  }

  showPending(text) {
    this.dropPending()
    this.appendLine("dim pending", "", text)
  }

  dropPending() {
    this.logTarget.querySelector(".pending")?.remove()
  }

  appendLine(cls, prompt, text, row) {
    const div = document.createElement("div")
    div.className = `ln ${cls}`
    if (row) {
      div.dataset.bentoId = row.id
      div.dataset.bentoRole = row.role
    }
    if (prompt) {
      const span = document.createElement("span")
      span.className = "prompt"
      span.textContent = prompt
      div.appendChild(span)
    }
    div.appendChild(document.createTextNode(text))
    this.logTarget.appendChild(div)
    return div
  }

  scrollBottom() {
    this.logTarget.scrollTop = this.logTarget.scrollHeight
  }
}