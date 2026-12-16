import { Controller } from "@hotwired/stimulus"

// Sends its form when a choice inside it changes (the project select in the Hackatime pop-up, projects/link). Put it on the form, with
// `data-action="change->change-submit#submit"` on the form too (a change bubbles up from the radio). Arrow keys move a radio group's (or a select's) choice one
// step at a time, so the send waits a moment after the last change: walking down the list is one save, of where you stopped. The page that
// answers is a new one, so the controller remembers (sessionStorage) that focus was in the group and puts it back on the checked radio or the select.
// The page the save lands on starts at the top, so the scroll position is remembered too and put back (after Turbo's own scroll to the top), keeping the chosen row in view.
// Without JavaScript the form's own Save button, shown inside a <noscript>, does the same. Anything marked data-change-submit-target="hint" (a line that says
// choosing saves) is hidden until this controller has connected, so it is never shown where it would be untrue.
const WAIT = 500 // ms after the last change
const KEY = "change-submit-refocus"
const SCROLL_KEY = "change-submit-scroll"

export default class extends Controller {
  static targets = ["hint"]

  connect() {
    this.hintTargets.forEach((hint) => { hint.hidden = false })
    if (sessionStorage.getItem(KEY) !== this.element.id) return

    sessionStorage.removeItem(KEY)
    this.element.querySelector("input:checked, select")?.focus({ preventScroll: true })
    const y = Number(sessionStorage.getItem(SCROLL_KEY))
    sessionStorage.removeItem(SCROLL_KEY)
    if (y > 0) this.restoreScroll(y)
  }

  disconnect() {
    clearTimeout(this.timer)
    if (this.afterRender) document.removeEventListener("turbo:render", this.afterRender)
    if (this.frame) cancelAnimationFrame(this.frame)
  }

  restoreScroll(y) {
    const put = () => window.scrollTo({ top: y, behavior: "instant" })
    put()
    this.afterRender = put
    document.addEventListener("turbo:render", this.afterRender, { once: true })
    this.frame = requestAnimationFrame(put)
  }

  submit() {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.send(), WAIT)
  }

  send() {
    // Safari does not focus a radio that is clicked, so a change is enough to remember the group (focus then lands on the checked radio, which is where it belongs).
    sessionStorage.setItem(KEY, this.element.id)
    sessionStorage.setItem(SCROLL_KEY, String(Math.round(window.scrollY)))
    this.element.requestSubmit()
  }
}
