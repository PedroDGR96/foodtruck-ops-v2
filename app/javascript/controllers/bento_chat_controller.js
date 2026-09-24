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
  static targets = ["log", "form", "input"]

  connect() {
    this.host = this.formTarget.dataset.host || "user@bento"
    this.speech = this.formTarget.dataset.speech === "true"
    this.covert = this.formTarget.dataset.covert === "true"
    this.rendered = new Set()
    this.synced = false
    this.logTarget.querySelectorAll(".ln[data-bento-id]")
      .forEach((el) => this.rendered.add(el.dataset.bentoId))
    this.attempts = 0
    this.visibilityHandler = () => {
      if (document.visibilityState === "visible") this.reconcile()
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
    this.setAudioState(this.speech ? "som liga ao tocar" : "som off")
    this.scrollBottom()
  }

  disconnect() {
    document.removeEventListener("visibilitychange", this.visibilityHandler)
    document.removeEventListener("pointerdown", this.unlockHandler)
    document.removeEventListener("touchstart", this.unlockHandler)
    document.removeEventListener("keydown", this.unlockHandler)
    this.logTarget.removeEventListener("click", this.downloadHandler)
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

  send(event) {
    event.preventDefault()
    const raw = this.inputTarget.value
    const text = raw.trim()
    if (!text || this.inputTarget.disabled) return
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
      body: JSON.stringify({
        model: "bento-mvp",
        messages: [{ role: "user", content: text }],
        max_tokens: 1600,
        temperature: 0.85
      })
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