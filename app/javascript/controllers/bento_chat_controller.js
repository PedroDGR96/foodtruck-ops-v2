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
//   /files         — list files already shared, click a line to download
//   /som           — speak a test phrase to verify the audio path
// Assistant replies may carry an `@file:name` / `@fim` block; the client
// downloads the produced file and clips the block out of display and speech.
export default class extends Controller {
  static targets = ["log", "form", "input", "attach", "mic", "mode", "camera", "cameraPanel", "cameraPreview", "cameraSnapshot", "audioToggle", "callIndicator", "lookRequest", "lookCountdown", "autoLook", "autoLookInterval"]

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
    this.logTarget.querySelectorAll(".ln[data-bento-id]")
      .forEach((el) => this.rendered.add(el.dataset.bentoId))
    this.attempts = 0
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
    this.pagehideHandler = () => {
      this.stopCamera()
      this.cancelRecording()
    }
    window.addEventListener("pagehide", this.pagehideHandler)
    this.visibilityHandler = () => {
      if (document.visibilityState === "visible") this.reconcile()
      else {
        this.stopCamera()
        this.cancelRecording()
      }
    }
    document.addEventListener("visibilitychange", this.visibilityHandler)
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
    this.setAudioEnabledState()
    this.setAudioState(this.speech ? "som liga ao tocar" : "som off")
    this.scrollBottom()
  }

  disconnect() {
    window.removeEventListener("pagehide", this.pagehideHandler)
    document.removeEventListener("visibilitychange", this.visibilityHandler)
    document.removeEventListener("pointerdown", this.unlockHandler)
    document.removeEventListener("touchstart", this.unlockHandler)
    document.removeEventListener("keydown", this.unlockHandler)
    this.logTarget.removeEventListener("click", this.downloadHandler)
    this.modeTarget.removeEventListener("change", this.modeHandler)
    this.stopCamera()
    this.cancelRecording()
    if (this.audioCtx) this.audioCtx.close()
    clearTimeout(this.timeout)
  }

  unlock() {
    if (!this.speech) return
    const Ctx = window.AudioContext || window.webkitAudioContext
    if (!Ctx) {
      this.setAudioState("som indisponível")
      return
    }
    try {
      if (!this.audioCtx) this.audioCtx = new Ctx()
      if (this.audioCtx.state === "suspended") this.audioCtx.resume()
      this.setAudioState("som pronto")
    } catch (_) {
      this.setAudioState("som bloqueado")
    }
  }

  setAudioState(state) {
    const bar = document.querySelector("#bar .st")
    if (bar) bar.textContent = `── ${state}`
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

  send(event) {
    event.preventDefault()
    if (this.uploadingImage) {
      if (!this.covert) this.consoleLine("[worker] aguarde o envio da imagem", "dim")
      return
    }
    const raw = this.inputTarget.value
    const text = raw.trim()
    if (!text || this.inputTarget.disabled) return
    this.clearAutoLook()
    this.inputTarget.value = ""
    this.inputTarget.focus()

    if (text[0] === "/") {
      this.runCommand(text)
      return
    }
    this.postMessage(text)
  }

  postMessage(text) {
    this.inputTarget.disabled = true
    this.attempts = 0
    if (!this.covert) {
      this.showPending("[worker] aguardando upstream…")
      this.scrollBottom()
    }

    fetch("/v1/chat/completions", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(this.completionsBody(text))
    })
      .then(async (response) => {
        if (!response.ok) {
          const payload = await response.json().catch(() => null)
          if (!this.covert) {
            this.dropPending()
            this.appendLine("err", "", `erro: ${payload?.error?.message || payload?.error || `HTTP ${response.status}`}`)
          }
          return
        }
        this.clearPendingImage()
        this.reconcile()
      })
      .catch(() => {
        // Network died under us (screen lock / background). The server keeps
        // running; repair from the server instead of failing hard.
        if (!this.covert) this.showPending("[worker] reconectando…")
        this.scheduleReconcile(400)
      })
      .finally(() => {
        this.inputTarget.disabled = false
        this.inputTarget.focus()
      })
  }

  // Request body for the completion POST; an attached image travels as an
  // image_id the server resolves into the multimodal payload.
  completionsBody(text) {
    const body = {
      model: "bento-mvp",
      mode: this.mode,
      messages: [{ role: "user", content: text }],
      max_tokens: 1600,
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
        this.pickFileToShare(args[0] || undefined)
        break
      case "/files":
        this.listFiles()
        break
      case "/som":
        this.verifyAudio()
        break
      default:
        this.consoleLine(`comando desconhecido: ${command}`, "err")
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
    if (!navigator.mediaDevices?.getUserMedia) {
      if (!this.covert) this.consoleLine("[camera] câmera não suportada neste navegador", "err")
      return
    }

    const generation = ++this.cameraGeneration
    this.cameraPending = true
    try {
      const stream = await navigator.mediaDevices.getUserMedia({
        video: { facingMode: "user" },
        audio: false
      })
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
    this.cameraTarget.classList.toggle("active", active)
    this.cameraTarget.setAttribute("aria-pressed", active ? "true" : "false")
    this.cameraTarget.title = active ? "desligar câmera" : "ligar câmera"
  }

  async requestLook() {
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content || ""
    try {
      const response = await fetch("/v1/chat/look", {
        method: "POST",
        headers: { "Content-Type": "application/json", "X-CSRF-Token": csrf },
        body: JSON.stringify({ event: "look_requested", interval_seconds: this.autoLookSeconds })
      })
      if (!response.ok) {
        if (!this.covert) this.consoleLine(`[camera] look indisponível (HTTP ${response.status})`, "err")
        return
      }
      this.lookRequestActive = true
      if (!this.cameraStream) await this.toggleCamera()
      if (this.cameraStream) this.captureSnapshot()
      else this.lookRequestActive = false
    } catch (_) {
      this.lookRequestActive = false
      if (!this.covert) this.consoleLine("[camera] look indisponível (sem conexão)", "err")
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
    this.inputTarget.disabled = false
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
    this.inputTarget.disabled = true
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
      fetch("/v1/chat/files", {
        method: "POST",
        headers: { "X-CSRF-Token": csrf },
        body: form
      })
        .then(async (response) => {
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
          if (!this.covert) this.consoleLine("erro ao anexar imagem (sem conexão)", "err")
          this.finishImageUpload()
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

  // --- file sharing tool -------------------------------------------------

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
    try {
      const response = await fetch("/v1/chat/files", {
        method: "POST",
        headers: { "X-CSRF-Token": csrf },
        body: form
      })
      const payload = await response.json().catch(() => null)
      if (!response.ok) {
        this.consoleLine(`erro ao compartilhar (HTTP ${response.status})`, "err")
        return
      }
      this.consoleLine(`compartilhado: ${payload?.name || name} (${file.size} B)`)
    } catch (_) {
      this.consoleLine("erro ao compartilhar (sem conexão)", "err")
    }
  }

  async listFiles() {
    try {
      const response = await fetch("/v1/chat/files")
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
    if (this.micTarget) this.micTarget.hidden = !this.stt || !this.audioEnabled
  }

  toggleAudio() {
    this.audioEnabled = !this.audioEnabled
    this.cancelRecording()
    this.setAudioEnabledState()
    try {
      window.localStorage.setItem("bento-audio-enabled", this.audioEnabled ? "1" : "0")
    } catch (_) {
      return this.audioEnabled
    }
    return this.audioEnabled
  }

  setCallState(active) {
    if (this.callIndicatorTarget) this.callIndicatorTarget.hidden = !active
    if (this.micTarget) {
      this.micTarget.classList.toggle("recording", active)
      this.micTarget.title = active ? "parar gravação" : "gravar áudio (STT)"
    }
  }

  async toggleRecording() {
    if (!this.stt || !this.audioEnabled) return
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
      const stream = await navigator.mediaDevices.getUserMedia({ audio: true })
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
      this.setCallState(true)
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
      this.setCallState(false)
      return
    }
    if (this.stoppingRecording) {
      this.setCallState(false)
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
    this.setCallState(false)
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
    this.setCallState(false)
  }

  async transcribeRecording() {
    const recorder = this.recorder
    const chunks = this.recordingChunks || []
    this.stoppingRecording = false
    this.recorder = null
    this.recordingChunks = []
    this.releaseRecordingStream()
    this.setCallState(false)
    if (!recorder || !chunks.length) return

    const blob = new Blob(chunks, { type: recorder.mimeType || "audio/webm" })
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content || ""
    try {
      const response = await fetch("/v1/chat/transcribe", {
        method: "POST",
        headers: { "Content-Type": blob.type, "X-CSRF-Token": csrf },
        body: blob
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
    if (!this.speech || !text || !this.audioCtx) return
    if (this.bufferSource) {
      try { this.bufferSource.stop() } catch (_) { /* already stopped */ }
      this.bufferSource = null
    }
    try {
      const response = await fetch(`/v1/chat/speech?text=${encodeURIComponent(text)}`)
      if (!response.ok) {
        if (!this.covert) this.consoleLine(`[audio] sem som (HTTP ${response.status})`, "err")
        return
      }
      const buffer = await response.arrayBuffer()
      if (this.audioCtx.state === "suspended") await this.audioCtx.resume()
      const audio = await this.audioCtx.decodeAudioData(buffer)
      const source = this.audioCtx.createBufferSource()
      source.buffer = audio
      source.connect(this.audioCtx.destination)
      this.bufferSource = source
      source.onended = () => { if (this.bufferSource === source) this.bufferSource = null }
      source.start()
    } catch (_) {
      if (!this.covert && options.prompt !== "/som") {
        this.consoleLine("[audio] falha ao reproduzir — tente /som", "err")
      }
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
    this.reconciling = true
    try {
      const response = await fetch("/v1/chat/messages")
      if (!response.ok) return false
      const rows = await response.json()

      const last = rows[rows.length - 1]
      const orphan = Boolean(last && last.role === "user")

      if (this.covert) {
        // Blank screen, audible replies: the first pass just seeds the id
        // registry (nothing spoken — a full reload must not re-say the last
        // reply); later passes speak assistant rows that are genuinely new.
        if (!this.synced) {
          this.synced = true
          rows.forEach((row) => this.rendered.add(row.id))
          if (orphan) {
            this.attempts += 1
            if (this.attempts < 6) this.scheduleReconcile(8000)
          }
          return true
        }
        let newAssistant = null
        rows.forEach((row) => {
          if (this.rendered.has(row.id)) return
          this.rendered.add(row.id)
          if (row.role === "assistant") newAssistant = row
        })
        if (orphan && this.attempts < 6) {
          this.attempts += 1
          this.scheduleReconcile(8000)
        } else {
          this.attempts = 0
        }
        if (newAssistant && this.speech) {
          this.speak(this.attachFileBlock(newAssistant, newAssistant.content))
        }
        return true
      }

      let changed = false
      let lastNewAssistant = null
      rows.forEach((row) => {
        if (this.rendered.has(row.id)) return
        changed = true
        this.renderRow(row)
        this.rendered.add(row.id)
        if (row.role === "assistant") lastNewAssistant = row
      })

      if (orphan) {
        if (this.attempts === 0) this.showPending("[worker] aguardando upstream…")
        else this.showPending("[worker] reconectando…")
        this.attempts += 1
        if (this.attempts < 6) {
          this.scheduleReconcile(8000)
        } else {
          this.attempts = 999
          this.dropPending()
          this.appendLine("dim", "", "resposta interrompida — recarregue a página para continuar")
        }
      } else {
        this.dropPending()
        this.attempts = 0
      }

      if (lastNewAssistant && this.speech) {
        this.speak(this.attachFileBlock(lastNewAssistant, lastNewAssistant.content))
      }
      if (changed) this.scrollBottom()
      return true
    } finally {
      this.reconciling = false
    }
  }

  scheduleReconcile(delay) {
    clearTimeout(this.timeout)
    this.timeout = setTimeout(() => {
      if (this.attempts < 999) this.reconcile()
    }, delay)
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