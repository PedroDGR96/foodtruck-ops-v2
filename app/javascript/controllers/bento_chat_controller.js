import { Controller } from "@hotwired/stimulus"

// Ports the daemon's terminal-style send() and survives phone suspension:
// mobile browsers kill in-flight fetches on screen lock, but the server keeps
// generating and persists everything. So the console never trusts the POST
// response to render — it reconciles from GET /v1/chat/messages by message id,
// on reply, on network failure, on returning to the tab, and on a retry poll
// while the server still holds an unanswered user row. No duplicate rows, no
// lost replies, no sessionStorage replay.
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
    // Desktop browsers gate speechSynthesis behind a user gesture; the reply
    // speaks from an async poll, so prime the engine inside the first input
    // interaction (phone runs are unaffected).
    this.unlockHandler = () => this.unlock()
    this.inputTarget.addEventListener("pointerdown", this.unlockHandler, { once: true })
    this.inputTarget.addEventListener("keydown", this.unlockHandler, { once: true })
    this.scrollBottom()
  }

  disconnect() {
    document.removeEventListener("visibilitychange", this.visibilityHandler)
    this.inputTarget.removeEventListener("pointerdown", this.unlockHandler)
    this.inputTarget.removeEventListener("keydown", this.unlockHandler)
    clearTimeout(this.timeout)
  }

  unlock() {
    if (!this.speech || typeof window.speechSynthesis === "undefined") return
    try {
      const utterance = new SpeechSynthesisUtterance("")
      window.speechSynthesis.speak(utterance)
      window.speechSynthesis.cancel()
    } catch (_) {
      /* the engine stays quiet; speak() will still try on reply */
    }
  }

  send(event) {
    event.preventDefault()
    const text = this.inputTarget.value.trim()
    if (!text || this.inputTarget.disabled) return

    this.inputTarget.disabled = true
    this.inputTarget.value = ""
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
          this.inputTarget.focus()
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
        if (newAssistant && this.speech) this.speak(newAssistant.content)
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

      if (lastNewAssistant && this.speech) this.speak(lastNewAssistant.content)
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
      String(row.content || "")
        .split("\n").map((line) => line.trim()).filter(Boolean)
        .forEach((line) => this.appendLine("out", "", `=> ${line}`, row))
    }
  }

  // Phone-local voice: each reply is spoken by the device's own speech engine
  // (Android/iOS TTS) straight into the phone's Bluetooth headset — no audio
  // plumbing through the server. Off when the speech seam setting is false.
  speak(text) {
    if (!this.speech || !text || typeof window.speechSynthesis === "undefined") return
    const utterance = new SpeechSynthesisUtterance(text)
    const voice = this.pickVoice() || null
    utterance.lang = voice?.lang || "pt-BR"
    if (voice) utterance.voice = voice
    window.speechSynthesis.resume()
    window.speechSynthesis.cancel()
    window.speechSynthesis.speak(utterance)
  }

  // Prefer a pt-BR voice (voices load async after connect; report as needed).
  pickVoice() {
    const voices = window.speechSynthesis.getVoices()
    const pt = voices.filter((v) => v.lang && v.lang.toLowerCase().startsWith("pt"))
    return pt.find((v) => v.lang === "pt-BR") || pt[0] || null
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