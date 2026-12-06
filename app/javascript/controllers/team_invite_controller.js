import { Controller } from "@hotwired/stimulus"

// The invite pop-up's behavior (app/views/crew_invites/new.html.erb; the controller is named team-invite: a flags-off page's script list must not say "crew").
// It shows the team's link and copies it with the Copy button in the field ("Copied" for a moment). With no crew yet the link is asked for once when the
// pop-up opens (POST link: that starts the person's crew and gives its link); until it arrives the button is off. The clipboard write starts in the click itself,
// so Safari counts it as the person's own. Where the browser refuses, the link is selected so it can be copied by hand.
const COPIED_MS = 2000
const TAIL = 8 // the last characters of the address that stay visible when the middle is cut (the view makes the same split)

export default class extends Controller {
  static targets = [ "url", "copy", "note" ]
  static values = { linkUrl: String, generalLink: String }

  connect() {
    this.link = this.generalLinkValue || null
    if (!this.link && this.hasUrlTarget) this.ask() // a person who cannot invite (full team, cooling down) sees a sentence and no link
  }

  disconnect() {
    clearTimeout(this.timer)
  }

  async ask() {
    try {
      const response = await this.post(this.linkUrlValue)
      const body = await response.json()
      if (!response.ok) throw new Error(body.error || "That did not work. Try again.")
      this.show(body.url)
    } catch (error) {
      this.urlTarget.textContent = "No link yet"
      this.noteTarget.textContent = error.message
    }
  }

  show(url) {
    this.link = url
    const head = document.createElement("span")
    head.className = "crew-invite__url-head"
    head.textContent = url.slice(0, -TAIL)
    const tail = document.createElement("span")
    tail.className = "crew-invite__url-tail"
    tail.textContent = url.slice(-TAIL)
    this.urlTarget.replaceChildren(head, tail)
    this.copyTarget.disabled = false
  }

  copy() {
    if (!this.link) return
    this.write(this.link).then((ok) => {
      if (ok) return this.copied()
      this.noteTarget.textContent = "Could not copy by itself. The link is selected: copy it by hand."
      const range = document.createRange()
      range.selectNodeContents(this.urlTarget)
      const selection = window.getSelection()
      selection.removeAllRanges()
      selection.addRange(range)
    })
  }

  copied() {
    clearTimeout(this.timer)
    this.noteTarget.textContent = "Link copied."
    this.copyTarget.textContent = "Copied"
    this.timer = setTimeout(() => {
      this.copyTarget.textContent = "Copy"
      this.noteTarget.textContent = ""
    }, COPIED_MS)
  }

  // Starts the clipboard write right away; resolves to true or false (never throws).
  write(text) {
    if (!navigator.clipboard?.writeText) return Promise.resolve(false)
    return navigator.clipboard.writeText(text).then(() => true, () => false)
  }

  post(url) {
    const token = document.querySelector("meta[name=csrf-token]")?.content
    return fetch(url, {
      method: "POST", credentials: "same-origin",
      headers: { "Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": token || "" },
      body: "{}"
    })
  }
}
