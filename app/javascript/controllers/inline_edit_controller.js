import { Controller } from "@hotwired/stimulus"

// Inline editing on the Snapshot tab: a field saves by itself shortly after the last keystroke and when it loses focus (no edit mode, no save
// button). Each field is a plain input or textarea with data-field naming the ship column. Saves are sent as JSON to `url` (the snapshot route), so
// the server's checks and audit log apply as for any change. A picture slot works the same way: choosing a file uploads it at once.
export default class extends Controller {
  static targets = ["status"]
  static values = { url: String, imagesUrl: String }

  queue(event) {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.save(event.target), 900)
  }

  flush(event) {
    clearTimeout(this.timer)
    this.save(event.target)
  }

  async save(input) {
    const field = input.dataset.field
    if (input.dataset.saved === input.value) return
    this.say("Saving...")
    const response = await fetch(this.urlValue, {
      method: "PATCH",
      headers: { "Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": this.token() },
      body: JSON.stringify({ ship: { [field]: input.value } })
    })
    if (response.ok) {
      input.dataset.saved = input.value
      input.removeAttribute("aria-invalid")
      this.say("Saved")
    } else {
      input.setAttribute("aria-invalid", "true")
      const body = await response.json().catch(() => ({}))
      this.say(body.error || "Could not save")
    }
  }

  async upload(event) {
    const input = event.target
    if (!input.files.length) return
    const data = new FormData()
    data.append(`images[${input.dataset.position}][file]`, input.files[0])
    this.say("Uploading...")
    const response = await fetch(this.imagesUrlValue, { method: "POST", headers: { Accept: "application/json", "X-CSRF-Token": this.token() }, body: data })
    if (response.ok) {
      window.location.hash = "snapshot"
      window.location.reload()
    } else {
      const body = await response.json().catch(() => ({}))
      this.say(body.error || "Could not upload that picture")
    }
  }

  say(text) {
    if (this.hasStatusTarget) this.statusTarget.textContent = text
  }

  token() {
    return document.querySelector("meta[name=csrf-token]")?.content || ""
  }
}
