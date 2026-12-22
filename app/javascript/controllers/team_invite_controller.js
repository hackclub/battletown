import { Controller } from "@hotwired/stimulus"

// The invite pop-up's behavior (app/views/crew_invites/new.html.erb; the controller is named team-invite: a flags-off page's script list must not say "crew").
// It shows the team's link, says when it expires, and copies it with the Copy button in the field ("Copied" for a moment). With no crew yet (start) nothing is
// asked for until the "Get link" button is pressed (POST link: that starts the person's crew and gives its link). A crew whose link expired gets a fresh one
// asked for when the pop-up opens; until it arrives the button is off. The clipboard write starts in the click itself,
// so Safari counts it as the person's own. Where the browser refuses, the link is selected so it can be copied by hand.
const COPIED_MS = 2000
const TAIL = 8 // the last characters of the address that stay visible when the middle is cut (the view makes the same split)

export default class extends Controller {
  static targets = [ "url", "copy", "note", "expiry" ]
  static values = { linkUrl: String, generalLink: String, start: Boolean }

  connect() {
    this.link = this.generalLinkValue || null
    if (!this.link && this.hasUrlTarget && !this.startValue) this.ask() // a person who cannot invite (full team, cooling down) sees a sentence and no link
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
      this.expiryTarget.textContent = body.expires
    } catch (error) {
      this.urlTarget.textContent = "No link yet"
      this.expiryTarget.textContent = ""
      this.noteTarget.textContent = error.message
      if (this.startValue) this.copyTarget.disabled = false // they can press "Get link" again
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
    this.copyTarget.textContent = "Copy"
    this.copyTarget.disabled = false
  }

  copy() {
    if (!this.link) {
      this.copyTarget.disabled = true // one press, one request
      return this.ask()
    }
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
