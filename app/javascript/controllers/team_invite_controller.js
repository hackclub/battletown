import { Controller } from "@hotwired/stimulus"

// The invite pop-up's behavior (app/views/crew_invites/new.html.erb (the controller is named team-invite: a flags-off page's script list must not say "crew")), the sketch's flow with the fewest clicks:
//   1. Type a name: after a short pause the server suggests players (GET search), shown in a listbox under the box (an ARIA combobox: the box keeps focus,
//      Arrow keys move through the suggestions, Enter picks, Escape closes the list first and the pop-up only on the next press).
//   2. Pick someone: their personal invite is made at once (POST create: a link only they can join with, a ready-made message and their Slack profile
//      address), and the one button "Copy message & open Slack DM" is ready.
//   3. That button copies the message and opens their Slack profile in the same click (the clipboard write starts first and window.open runs in the same
//      turn, before anything is awaited, so Safari still counts it as the person's own click).
//   "Copy link" copies the crew's general link (whoever opens it asks to join; a crew member accepts). With no crew yet the link is asked for first, and
//   the copy is handed to the browser as a promise (ClipboardItem) so Safari keeps allowing it; where that is missing, the link is shown to copy by hand.
const DEBOUNCE_MS = 200
const MIN_LENGTH = 2

export default class extends Controller {
  static targets = [ "ask", "input", "list", "live", "picked", "face", "name", "send", "note", "copyLink", "linkNote", "linkField" ]
  static values = { searchUrl: String, createUrl: String, linkUrl: String, generalLink: String }

  connect() {
    this.results = []
    this.active = -1
    this.invite = null
    this.timer = null
  }

  disconnect() {
    clearTimeout(this.timer)
    this.abort?.abort()
  }

  // --- the search box ---

  type() {
    clearTimeout(this.timer)
    const text = this.inputTarget.value.trim()
    if (text.length < MIN_LENGTH) return this.close()
    this.timer = setTimeout(() => this.search(text), DEBOUNCE_MS)
  }

  async search(text) {
    this.abort?.abort()
    this.abort = new AbortController()
    try {
      const response = await fetch(`${this.searchUrlValue}?q=${encodeURIComponent(text)}`, {
        credentials: "same-origin", headers: { Accept: "application/json" }, signal: this.abort.signal
      })
      if (!response.ok) return this.close()
      this.show(await response.json(), text)
    } catch (error) {
      if (error.name !== "AbortError") this.close()
    }
  }

  show(results, text) {
    if (this.inputTarget.value.trim() !== text) return // the person kept typing: a newer answer is on its way
    this.results = results
    this.active = -1
    this.listTarget.replaceChildren()
    if (results.length === 0) {
      const none = document.createElement("li")
      none.className = "crew-invite__none"
      none.textContent = "Nobody found. Try a different name."
      this.listTarget.append(none)
      this.live("Nobody found.")
    } else {
      results.forEach((result, index) => this.listTarget.append(this.option(result, index)))
      this.live(`${results.length} ${results.length === 1 ? "person" : "people"} found. Use the arrow keys to choose.`)
    }
    this.listTarget.hidden = false
    this.inputTarget.setAttribute("aria-expanded", "true")
  }

  option(result, index) {
    const item = document.createElement("li")
    item.id = `crew-invite-option-${index}`
    item.setAttribute("role", "option")
    item.setAttribute("aria-selected", "false")
    item.className = "crew-invite__option"
    item.dataset.index = index
    item.append(this.face(result, "crew-invite__face"))
    const name = document.createElement("span")
    name.className = "crew-invite__option-name"
    name.textContent = result.name
    item.append(name)
    item.addEventListener("mousedown", (event) => event.preventDefault()) // the box keeps focus
    item.addEventListener("click", () => this.pick(result))
    return item
  }

  face(result, className) {
    const face = document.createElement("span")
    face.className = `${className} avatar avatar--tone-${result.tone}`
    face.setAttribute("aria-hidden", "true")
    if (result.avatar_url) {
      const img = document.createElement("img")
      img.className = "avatar__img"
      img.alt = ""
      img.width = 64
      img.height = 64
      img.src = result.avatar_url
      face.append(img)
    } else {
      face.textContent = result.initial
    }
    return face
  }

  keys(event) {
    const open = !this.listTarget.hidden
    if (event.key === "Escape" && open) {
      event.preventDefault()
      event.stopPropagation()
      return this.close()
    }
    if (!open || this.results.length === 0) return
    if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      event.preventDefault()
      const step = event.key === "ArrowDown" ? 1 : -1
      this.activate((this.active + step + this.results.length) % this.results.length)
    } else if (event.key === "Enter" && this.active >= 0) {
      event.preventDefault()
      this.pick(this.results[this.active])
    }
  }

  activate(index) {
    this.active = index
    this.listTarget.querySelectorAll("[role=option]").forEach((option, position) => {
      option.setAttribute("aria-selected", position === index ? "true" : "false")
    })
    this.inputTarget.setAttribute("aria-activedescendant", `crew-invite-option-${index}`)
    this.listTarget.children[index]?.scrollIntoView({ block: "nearest" })
  }

  close() {
    this.listTarget.hidden = true
    this.listTarget.replaceChildren()
    this.results = []
    this.active = -1
    this.inputTarget.setAttribute("aria-expanded", "false")
    this.inputTarget.removeAttribute("aria-activedescendant")
  }

  // --- the person picked ---

  async pick(result) {
    this.close()
    this.invite = null
    this.inputTarget.value = ""
    this.pickedTarget.hidden = false
    this.askTarget.hidden = true // the picked person takes the box's place; "Change" brings it back
    this.nameTarget.textContent = result.name
    this.faceTarget.replaceChildren(...this.face(result, "x").childNodes)
    this.faceTarget.className = `crew-invite__face avatar avatar--tone-${result.tone}`
    this.sendTarget.disabled = true
    this.noteTarget.textContent = "Getting their link..."
    this.live(`${result.name} picked.`)
    try {
      const response = await this.post(this.createUrlValue, { slug: result.slug })
      const body = await response.json()
      if (!response.ok) throw new Error(body.error || "That did not work. Try again.")
      this.invite = body
      this.sendTarget.disabled = false
      this.noteTarget.textContent = body.slack_url ? "Copies a message with their own link and opens their Slack profile." : "Copies a message with their own link."
      this.sendTarget.focus()
    } catch (error) {
      this.noteTarget.textContent = error.message
    }
  }

  change() {
    this.invite = null
    this.pickedTarget.hidden = true
    this.askTarget.hidden = false
    this.noteTarget.textContent = ""
    this.inputTarget.focus()
  }

  // The one button: copy the message and open the person's Slack profile, both in this click.
  send() {
    const invite = this.invite
    if (!invite) return
    const copied = this.write(invite.message)
    if (invite.slack_url) window.open(invite.slack_url, "_blank", "noopener")
    copied.then((ok) => {
      this.noteTarget.textContent = ok
        ? `Message copied${invite.slack_url ? ". Slack is opening, so paste it there." : "."}`
        : "Could not copy by itself. Copy the message below by hand."
      if (!ok) this.showByHand(invite.message)
    })
  }

  // --- the crew's general link ---

  copyLink() {
    this.linkNoteTarget.textContent = ""
    if (this.generalLinkValue) {
      this.write(this.generalLinkValue).then((ok) => this.linkCopied(ok, this.generalLinkValue))
      return
    }
    const asked = this.post(this.linkUrlValue, {}).then(async (response) => {
      const body = await response.json()
      if (!response.ok) throw new Error(body.error || "That did not work. Try again.")
      this.generalLinkValue = body.url
      return body.url
    })
    const settle = (url) => this.linkCopied(true, url)
    const fail = (error) => { this.linkNoteTarget.textContent = error.message }
    if (window.ClipboardItem && navigator.clipboard?.write) {
      const item = new window.ClipboardItem({ "text/plain": asked.then((url) => new Blob([url], { type: "text/plain" })) })
      navigator.clipboard.write([ item ]).then(() => asked.then(settle), () => asked.then((url) => this.linkCopied(false, url), fail))
    } else {
      asked.then((url) => this.write(url).then((ok) => this.linkCopied(ok, url)), fail)
    }
  }

  linkCopied(ok, url) {
    this.linkNoteTarget.textContent = ok ? "Link copied. Anyone who opens it asks to join, and you accept them." : "Could not copy by itself. Copy the link below by hand."
    if (!ok) this.showLink(url)
  }

  // --- helpers ---

  // Starts the clipboard write right away; resolves to true or false (never throws).
  write(text) {
    if (!navigator.clipboard?.writeText) return Promise.resolve(false)
    return navigator.clipboard.writeText(text).then(() => true, () => false)
  }

  showByHand(text) {
    this.showLink(text)
  }

  showLink(text) {
    this.linkFieldTarget.value = text
    this.linkFieldTarget.hidden = false
    this.linkFieldTarget.select()
  }

  post(url, body) {
    const token = document.querySelector("meta[name=csrf-token]")?.content
    return fetch(url, {
      method: "POST", credentials: "same-origin",
      headers: { "Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": token || "" },
      body: JSON.stringify(body)
    })
  }

  live(text) {
    this.liveTarget.textContent = text
  }
}
