import { Controller } from "@hotwired/stimulus"

// The admin message page: keeps the Slack-style preview in step with the form. On every change (after a short pause) it posts the form as typed to the
// preview address and swaps in the server-rendered result; the server does all the filling-in, so what you see is what Dms::Preview computes. It also
// finds players for "preview as" (a search by display name) and puts a {variable} into the box you were last typing in.
export default class extends Controller {
  static targets = ["form", "output", "search", "player", "testPlayer"]
  static values = { previewUrl: String, playersUrl: String, messageId: String }

  connect() {
    this.lastField = null
    this.formTarget.addEventListener("focusin", (event) => {
      if (event.target.matches("[data-message-editor-target='body']")) this.lastField = event.target
    })
  }

  disconnect() {
    clearTimeout(this.timer)
    clearTimeout(this.searchTimer)
  }

  refresh() {
    this.#syncTestPlayer()
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.#render(), 250)
  }

  insert(event) {
    const field = this.lastField || this.formTarget.querySelector("[data-message-editor-target='body']")
    if (!field) return

    const text = `{${event.currentTarget.dataset.variable}}`
    const start = field.selectionStart ?? field.value.length
    const end = field.selectionEnd ?? field.value.length
    field.setRangeText(text, start, end, "end")
    field.focus()
    field.dispatchEvent(new Event("input", { bubbles: true }))
  }

  findPlayers() {
    clearTimeout(this.searchTimer)
    this.searchTimer = setTimeout(async () => {
      const chosen = this.playerTarget.value
      const url = new URL(this.playersUrlValue, window.location.origin)
      url.searchParams.set("q", this.searchTarget.value)
      const response = await fetch(url, { headers: { Accept: "text/html" }, credentials: "same-origin" })
      if (!response.ok) return

      this.playerTarget.innerHTML = await response.text()
      const keep = Array.from(this.playerTarget.options).find((option) => option.value === chosen)
      if (keep) this.playerTarget.value = chosen
      this.refresh()
    }, 250)
  }

  async #render() {
    const body = new FormData(this.formTarget)
    body.set("player_id", this.playerTarget.value)
    if (this.messageIdValue) body.set("message_id", this.messageIdValue)
    const token = this.formTarget.querySelector("input[name='authenticity_token']")
    if (token) body.set("authenticity_token", token.value)
    body.delete("_method")

    try {
      const response = await fetch(this.previewUrlValue, { method: "POST", body, headers: { Accept: "text/html" }, credentials: "same-origin" })
      if (response.ok) this.outputTarget.innerHTML = await response.text()
    } catch (_error) {
      // The old preview stays when the request fails; the next change tries again.
    }
  }

  #syncTestPlayer() {
    if (this.hasTestPlayerTarget) this.testPlayerTarget.value = this.playerTarget.value
  }
}
