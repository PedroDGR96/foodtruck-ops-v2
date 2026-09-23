import { Controller } from "@hotwired/stimulus"

// Ports the daemon's terminal-style send(): appends the prompt echo, a dim
// pending line, then renders the reply as `=>` lines with `[stderr]` thinking
// lines. The server keeps the bounded window — this only posts the pasted
// message and renders what comes back. No sessionStorage replay.
export default class extends Controller {
  static targets = ["log", "form", "input"]

  connect() {
    this.host = this.formTarget.dataset.host || "user@bento"
    this.scrollBottom()
  }

  send(event) {
    event.preventDefault()
    const text = this.inputTarget.value.trim()
    if (!text || this.inputTarget.disabled) return

    this.appendLine("user", `${this.host}:~$ `, text)
    const pending = this.appendLine("dim", "", "[worker] aguardando upstream…")
    this.inputTarget.disabled = true
    this.inputTarget.value = ""
    this.scrollBottom()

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
        const payload = await response.json().catch(() => null)
        if (!response.ok) {
          throw new Error(payload?.error?.message || payload?.error || `HTTP ${response.status}`)
        }
        const message = payload?.choices?.[0]?.message || {}
        String(message.reasoning_content || "")
          .split("\n")
          .map((line) => line.trim())
          .filter(Boolean)
          .forEach((line) => this.appendLine("dim", "", `[stderr] ${line}`))
        String(message.content || "")
          .split("\n")
          .map((line) => line.trim())
          .filter(Boolean)
          .forEach((line) => this.appendLine("out", "", `=> ${line}`))
      })
      .catch((error) => {
        this.appendLine("dim", "", "[retrying upstream…]")
        this.appendLine("err", "", `erro: ${error.message || error}`)
      })
      .finally(() => {
        pending.remove()
        this.inputTarget.disabled = false
        this.scrollBottom()
        this.inputTarget.focus()
      })
  }

  appendLine(cls, prompt, text) {
    const div = document.createElement("div")
    div.className = `ln ${cls}`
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