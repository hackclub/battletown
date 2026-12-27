import { Controller } from "@hotwired/stimulus"

// The address step's lazy frame, from first paint to a card (or a way out). The frame is lazy on purpose: eager would ask Hack Club Auth on
// every item page view. Two things follow, and this controller covers both.
//
// 1. Reaching it by keyboard. A frame that has not loaded has nothing to Tab to, so a keyboard user below the fold would skip the dropdown.
//    The loading line is focusable: focusing it starts the load, and the select (or the line saying why there is none) takes focus on arrival.
// 2. Getting out of "Loading...". Turbo only reports an answer it can read. A request that never gets one (offline, blocked, a hang) leaves
//    the line there for good, so a failed fetch, a reply with no card in it, or no reply in time all show the same short message with a
//    "Try again" button. The frame keeps its aria-live, so whatever it shows is announced.
export default class extends Controller {
  static targets = ["failure"]
  static values = { timeout: { type: Number, default: 12000 } }

  connect() {
    this.waiting = false
    // Kept to put back on "Try again": the server-rendered line, with its focus handler.
    this.loading = this.frame.querySelector("[data-address-card-loading]")?.cloneNode(true)
    // Kept too: Turbo moves a frame's src to wherever a redirect ended (a session that ended sends it to the home page), and "Try again" must
    // ask for the addresses, not for that page.
    this.src = this.frame.getAttribute("src")
  }

  disconnect() {
    clearTimeout(this.timer)
  }

  get frame() {
    return this.element.querySelector("turbo-frame[id^='address-card']") // one per pop-up in the Armoury, "address-card" on the item page
  }

  // Focus on the loading line: start the load now rather than when the frame scrolls into view. Not while a request is under way or done
  // (setting the style again would restart it); the card then still takes focus when it arrives.
  load() {
    this.waiting = true
    const frame = this.frame
    if (frame.loading !== "eager" && !frame.hasAttribute("busy") && !frame.hasAttribute("complete")) frame.loading = "eager"
  }

  // The clock runs from the request, not from the page: below the fold nothing is asked for until the card is reached.
  started(event) {
    if (event.target === this.frame) this.startTimer()
  }

  // Any answer, even an error page, stops the clock: what it holds is then dealt with by the frame-load / frame-missing events.
  answered(event) {
    if (event.target === this.frame) clearTimeout(this.timer)
  }

  loaded(event) {
    if (event.target !== this.frame) return
    clearTimeout(this.timer)
    if (!this.waiting) return
    this.waiting = false
    const active = document.activeElement
    if (active && active !== document.body) return // they have gone on to something else while it loaded
    this.focusFirst(this.frame.querySelector("select") || this.frame.querySelector("p[id^='address-']"))
  }

  // An answer with no card in it (a server error, a session that ended): Turbo would print "Content missing" with nothing to press.
  frameMissing(event) {
    if (event.target !== this.frame) return
    event.preventDefault()
    this.fail()
  }

  // No answer at all (offline, blocked, the connection dropped).
  fetchError(event) {
    if (event.target === this.frame) this.fail()
  }

  retry() {
    const frame = this.frame
    this.waiting = true
    this.startTimer()
    const loading = this.loading?.cloneNode(true)
    if (loading) frame.replaceChildren(loading)
    frame.removeAttribute("complete")
    // Setting the src loads an eager frame; setting the style loads a lazy one; otherwise only a reload does.
    const moved = this.src && frame.getAttribute("src") !== this.src
    if (moved) frame.src = this.src
    if (frame.loading !== "eager") frame.loading = "eager"
    else if (!moved) frame.reload()
    loading?.focus()
  }

  fail() {
    clearTimeout(this.timer)
    const frame = this.frame
    const active = document.activeElement
    const holdsFocus = frame.contains(active) || (this.waiting && (!active || active === document.body))
    this.waiting = false
    frame.replaceChildren(this.failureTarget.content.cloneNode(true))
    if (holdsFocus) frame.querySelector("button")?.focus()
  }

  startTimer() {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.fail(), this.timeoutValue)
  }

  // A message has no tab stop of its own; it takes one only to receive focus.
  focusFirst(element) {
    if (!element) return
    if (!element.matches("select, a, button, [tabindex]")) element.tabIndex = -1
    element.focus()
  }
}
