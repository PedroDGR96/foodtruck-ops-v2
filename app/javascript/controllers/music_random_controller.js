import { Controller } from "@hotwired/stimulus"

// The 🎵 button in the console nav.
//
// It posts to the app, the app asks the host daemon, the daemon owns the mpv.
// The browser never talks to the daemon directly, so the consent rules stay in
// one auditable place instead of being duplicated here.
//
// Toggle semantics: if our track is already playing this press stops it. The
// server decides which — the client is told, it does not guess.
export default class extends Controller {
  static targets = ["button", "label"]
  static values = { url: String }

  connect() {
    this.busy = false;
  }

  async toggle(event) {
    event.preventDefault();
    if (this.busy) return;

    this.busy = true;
    this.buttonTarget?.classList.add("opacity-60", "pointer-events-none");

    try {
      const response = await fetch(this.urlValue, {
        method: "POST",
        headers: {
          Accept: "application/json",
          "X-CSRF-Token": this.csrfToken(),
        },
        credentials: "same-origin",
      });

      const data = await response.json().catch(() => ({}));

      if (data.error) {
        this.setLabel(data.error, true);
      } else if (data.stopped) {
        this.setLabel(data.track ? `parou · ${data.track}` : "parou", false);
      } else {
        this.setLabel(`▶ ${data.track || "a tocar"}`, false);
      }
    } catch (error) {
      this.setLabel("o leitor não respondeu", true);
    } finally {
      this.busy = false;
      this.buttonTarget?.classList.remove("opacity-60", "pointer-events-none");
    }
  }

  setLabel(text, isError) {
    if (!this.hasLabelTarget) return;
    this.labelTarget.textContent = text;
    this.labelTarget.classList.toggle("text-rose-500", Boolean(isError));
    this.labelTarget.classList.toggle("text-emerald-600", !isError);
  }

  csrfToken() {
    return document.querySelector('meta[name="csrf-token"]')?.content || "";
  }
}
