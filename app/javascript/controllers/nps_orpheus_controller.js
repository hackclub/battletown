import { Controller } from "@hotwired/stimulus"

// Orpheus, the in-app survey prompt (app/views/nps/_orpheus.html.erb; words in config/nps_copy.yml; styles in nps.css).
//
// The mascot peeks up from the bottom-right corner (a strip along the bottom on a phone) and its speech bubble asks the question with ten
// numbered boxes. The bubble is never modal: nothing takes focus by itself, the page behind keeps working, and Escape does nothing there.
//
// Picking a number opens a real modal <dialog> (showModal: the page behind is inert, focus stays inside and goes back to the number on close)
// for the two optional questions. The click was an answer, so:
//   - "Send" (the only button) sends the score and whatever was typed; both questions are optional, so Send with both empty sends the score alone;
//   - closing the pop-up any other way (the X, Escape, a click outside) sends the score alone, and asks nothing more;
//   - "Change" is the one way out that sends nothing: it closes the pop-up and goes back to the boxes.
// The score is never sent twice: one request at a time (the buttons are disabled while it is out) and the server keeps one answer per
// prompt, so a repeat is a no-op there too. A failed send keeps the pop-up open with a message; nothing typed is lost. After a send Orpheus
// says thanks in the bubble (with confetti) and leaves after a few seconds. "Not now" is one server write that lets the clock run for the
// next round. Closing the tab or leaving the page is not a dismissal and stores nothing.
//
// The brief Orpheus (data-nps-orpheus-brief-value, set by the server for someone who wrote feedback in the last few days) has no pop-up:
// picking a number sends it at once, and the thanks shows a small "Want to give feedback too?" link to /feedback instead of the two
// questions. It stays a little longer, and not while that link is pointed at or focused. A failed send says so in the bubble.
//
// The server decides on every page whether Orpheus is there at all, so nothing here survives a visit except a localStorage note that lets
// another open tab hide it at once. Motion is skipped for prefers-reduced-motion (the CSS transitions are zeroed there too, so the waits
// below are zero as well). The content security policy has no inline styles: everything moves through classes and custom properties.
const THANKS_FOR = 3200 // ms the thanks stays in the bubble
const GONE_FOR = 1750 // ms "Aww. Next round, then." stays before Orpheus leaves
const THANKS_WITH_LINK_FOR = 8000 // ms the brief Orpheus's thanks and its link stay
const PHONE = "(max-width: 40rem)"

export default class extends Controller {
  static targets = ["mascot", "bubble", "ask", "thanks", "box", "skip", "dialog", "title", "form", "chip", "change", "error", "send", "count", "text", "live", "more", "problem"]
  static values = { url: String, dismissUrl: String, store: String, copy: Object, avoid: String, window: String, brief: Boolean }

  connect() {
    this.reduced = matchMedia("(prefers-reduced-motion: reduce)").matches
    this.busy = false
    this.score = null
    this.opener = null
    this.finished = false
    this.timers = []
    // Never inside a frame; not when another tab already answered or sent Orpheus away for this prompt.
    if (window.top !== window || this.closedElsewhere()) return

    this.element.hidden = false
    this.watchDialogs()
    this.lift()
    this.onResize = () => this.lift()
    window.addEventListener("resize", this.onResize)
    // The page can scroll under a fixed Orpheus: where it stands on the band of controls, keep it standing on it.
    if (this.avoidValue) {
      this.onScroll = () => { if (!this.scrollFrame) this.scrollFrame = requestAnimationFrame(() => { this.scrollFrame = null; this.lift() }) }
      window.addEventListener("scroll", this.onScroll, { passive: true })
    }
    // Slide up from the edge: the class is added a frame after the first paint, so the transition has something to start from.
    this.frame = requestAnimationFrame(() => this.frame = requestAnimationFrame(() => this.element.classList.add("nps-ask--in")))
  }

  disconnect() {
    cancelAnimationFrame(this.frame)
    cancelAnimationFrame(this.scrollFrame)
    document.documentElement.style.removeProperty("--nps-clear")
    this.timers.forEach((timer) => clearTimeout(timer))
    this.observer?.disconnect()
    if (this.onResize) window.removeEventListener("resize", this.onResize)
    if (this.onScroll) window.removeEventListener("scroll", this.onScroll)
  }

  // ---- showing and hiding ----

  closedElsewhere() {
    try { return !!this.storeValue && window.localStorage.getItem(this.storeValue) === "1" } catch { return false }
  }

  remember() {
    try { window.localStorage.setItem(this.storeValue, "1") } catch { /* private mode: the other tabs simply ask again */ }
  }

  // Another tab answered or sent Orpheus away for this same prompt.
  storage(event) {
    if (event.key === this.storeValue && event.newValue === "1") this.hide()
  }

  // Turbo snapshots the page for Back and Forward: never with Orpheus in it (the next page asks the server again).
  leave() {
    this.hide()
  }

  hide() {
    this.finished = true
    this.shut()
    this.element.hidden = true
    document.documentElement.style.removeProperty("--nps-clear")
  }

  // A modal pop-up elsewhere on the page (the free sticker, the guide question, an item, Settings) is the page's own business: Orpheus steps aside while it is open.
  watchDialogs() {
    const other = () => Array.from(document.querySelectorAll("dialog[open]")).some((dialog) => !this.element.contains(dialog))
    const sync = () => this.element.classList.toggle("nps-ask--away", other())
    sync()
    this.observer = new MutationObserver(sync)
    this.observer.observe(document.body, { attributes: true, attributeFilter: ["open"], subtree: true })
  }

  // Where Orpheus stands. Whole figure in the corner when the window is wide enough; otherwise, or on a phone, just its head beside the bubble
  // (the .nps-ask--perch class). On the dashboard the next-step band holds the page's own controls: where Orpheus would stand on top of one of
  // them it first shrinks to the head, and if even that covers one it moves up to stand on the band instead. Measured with Orpheus at rest,
  // so the answer does not flip back and forth.
  lift() {
    if (!this.hasMascotTarget) return

    const phone = matchMedia(PHONE).matches
    this.mascotTarget.style.removeProperty("--nps-lift")
    this.element.classList.toggle("nps-ask--perch", phone)
    this.makeRoom(phone)
    const band = this.avoidValue ? document.querySelector(this.avoidValue) : null
    if (!band || !this.covers(band)) return

    if (!phone) this.element.classList.add("nps-ask--perch")
    if (phone || this.covers(band)) this.mascotTarget.style.setProperty("--nps-lift", `${Math.max(0, window.innerHeight - band.getBoundingClientRect().top + 8)}px`)
  }

  // On a phone the strip is as tall as the page's own end: the page gets that much room at its foot, so everything can be scrolled clear of the strip.
  makeRoom(phone) {
    const root = document.documentElement.style
    if (phone && !this.element.hidden) root.setProperty("--nps-clear", `${this.mascotTarget.offsetHeight}px`)
    else root.removeProperty("--nps-clear")
  }

  // True when Orpheus, at rest, stands on one of the band's controls.
  covers(band) {
    this.element.classList.add("nps-ask--measure") // at rest and not mid-slide, for this one forced layout
    const box = this.mascotTarget.getBoundingClientRect()
    this.element.classList.remove("nps-ask--measure")
    return Array.from(band.querySelectorAll("a, button, input, select, textarea, summary")).some((control) => {
      const rect = control.getBoundingClientRect()
      return rect.width > 0 && rect.height > 0 && rect.left < box.right && rect.right > box.left && rect.top < box.bottom && rect.bottom > box.top
    })
  }

  // ---- a number is picked: the pop-up ----

  pick(event) {
    if (this.busy || this.finished) return

    this.opener = event.currentTarget
    this.score = event.currentTarget.value
    this.source = matchMedia(PHONE).matches ? "strip" : "orpheus"
    if (this.briefValue) return this.sendAlone() // no pop-up: the number is the whole answer

    this.chipTarget.textContent = this.score
    this.clearError()
    this.countAll()
    this.element.classList.add("nps-ask--open")
    if (!this.dialogTarget.open) this.dialogTarget.showModal()
    this.dialogTarget.scrollTop = 0
    // A keyboard or mouse goes straight to the first question; a phone would pop the keyboard up, so it starts at the title.
    const first = matchMedia("(pointer: fine)").matches ? this.textTargets[0] : this.titleTarget
    first.focus({ preventScroll: true })
  }

  // "Change": back to the boxes, nothing sent. What was typed stays until the next pick.
  change() {
    if (this.busy) return

    this.leaving = "change"
    this.dialogTarget.close()
  }

  // Closing the pop-up (the X, Escape, a click outside) sends the score alone.
  close() {
    this.sendAlone()
  }

  cancel(event) { // Escape
    event.preventDefault()
    this.sendAlone()
  }

  // A click on the backdrop lands on the dialog element itself (its sheet fills the dialog), but only count a press that started there too, so
  // dragging a text selection out of a field and letting go outside does not close it.
  backdropDown(event) {
    this.downOnBackdrop = event.target === this.dialogTarget
  }

  backdrop(event) {
    if (event.target === this.dialogTarget && this.downOnBackdrop) this.sendAlone()
    this.downOnBackdrop = false
  }

  // The browser closed it itself (a second Escape without a click in between ignores the cancel above): treat it as the same close.
  closed() {
    const how = this.leaving
    this.leaving = null
    this.element.classList.remove("nps-ask--open")
    if (how === "change") return this.returnFocus()
    if (how === "sent" || this.finished || this.busy) return

    this.sendAlone()
  }

  returnFocus() {
    if (this.opener?.isConnected && this.opener.offsetParent !== null) this.opener.focus({ preventScroll: true })
  }

  // Quietly closes the pop-up (nothing sent, nothing asked).
  shut() {
    if (!this.hasDialogTarget || !this.dialogTarget.open) return

    this.leaving = "sent"
    this.dialogTarget.close()
  }

  // ---- counters ----

  count(event) {
    this.countOne(event.currentTarget)
  }

  countAll() {
    this.textTargets.forEach((text) => this.countOne(text))
  }

  countOne(text) {
    const max = Number(text.getAttribute("maxlength")) || 300
    const left = max - text.value.length
    const count = this.countTargets.find((target) => target.dataset.for === text.name.replace(/^nps\[|\]$/g, ""))
    if (count) count.textContent = `${left} left`
  }

  // ---- answering ----

  // "Send": the score and what was typed (a field left empty, or only spaces, is not sent at all).
  send(event) {
    event.preventDefault()
    this.post({ withText: true })
  }

  // Every way of closing the pop-up but Change: the score alone.
  sendAlone() {
    this.post({ withText: false })
  }

  async post({ withText }) {
    if (this.busy || this.finished || !this.score) return

    this.busy = true
    this.clearError()
    this.setSending(true)
    try {
      const body = new URLSearchParams()
      body.set("window", this.windowValue)
      body.set("nps[score]", this.score)
      body.set("source", this.source || "orpheus")
      if (withText) {
        this.textTargets.forEach((text) => { if (text.value.trim()) body.set(text.name, text.value) })
      }
      const response = await fetch(this.urlValue, { method: "POST", headers: this.headers(), body, credentials: "same-origin" })
      if (response.status === 201 || response.status === 200) return this.thank()

      const problem = response.status === 422 ? await response.json().catch(() => ({})) : {}
      this.fail(problem.error === "window" ? this.copyValue.stale : (problem.message || this.copyValue.send_failed))
    } catch {
      this.fail(this.copyValue.send_failed)
    } finally {
      this.busy = false
      this.setSending(false)
    }
  }

  setSending(on) {
    const controls = this.hasSendTarget ? [this.sendTarget, this.changeTarget, ...this.boxTargets] : this.boxTargets
    controls.forEach((control) => { control.disabled = on })
    if (this.hasFormTarget) this.formTarget.toggleAttribute("aria-busy", on)
  }

  // The send did not go: the pop-up stays (or comes back) with the message and everything typed, and Send tries again.
  fail(message) {
    if (this.briefValue) { // no pop-up to come back to: the message goes in the bubble, and another number tries again
      this.problemTarget.textContent = message
      this.problemTarget.hidden = false
      return
    }

    this.errorTarget.textContent = message
    this.errorTarget.hidden = false
    if (!this.dialogTarget.open) {
      this.element.classList.add("nps-ask--open")
      this.dialogTarget.showModal()
    }
  }

  clearError() {
    ;[this.hasErrorTarget && this.errorTarget, this.hasProblemTarget && this.problemTarget].filter(Boolean).forEach((target) => {
      target.hidden = true
      target.textContent = ""
    })
  }

  thank() {
    this.finished = true
    this.remember()
    this.shut()
    if (this.hasFormTarget) this.formTarget.reset()
    this.announce(this.copyValue.sent)
    this.say(this.copyValue.thanks)
    this.element.classList.add("nps-ask--thanks")
    this.dispatch("thanked")
    this.thanksTarget.focus({ preventScroll: true }) // the number that had focus has just gone
    if (!this.hasMoreTarget) return this.later(() => this.leaveForNow(), this.wait(THANKS_FOR))

    this.moreTarget.hidden = false
    this.later(() => this.leaveWhenIdle(), THANKS_WITH_LINK_FOR) // not shortened for reduced motion: it is reading time
  }

  // The brief Orpheus leaves once its link is neither pointed at nor focused (a person about to follow it is not hurried away).
  leaveWhenIdle() {
    if (this.moreTarget.matches(":hover") || this.moreTarget.contains(document.activeElement)) return this.later(() => this.leaveWhenIdle(), 1000)

    this.leaveForNow()
  }

  // ---- sending Orpheus away ----

  async skip() {
    if (this.busy || this.finished) return

    this.busy = true
    this.setSending(true)
    try {
      const response = await fetch(this.dismissUrlValue, { method: "POST", headers: this.headers(), body: new URLSearchParams({ via: "not_now" }), credentials: "same-origin" })
      if (!response.ok) throw new Error("dismiss")

      this.finished = true
      this.remember()
      this.say(this.copyValue.not_now)
      this.announce(this.copyValue.gone)
      this.element.classList.add("nps-ask--thanks")
      this.thanksTarget.focus({ preventScroll: true })
      this.later(() => this.leaveForNow(), this.wait(GONE_FOR))
    } catch {
      // Nothing was saved: Orpheus stays so the person can try again.
      this.announce(this.copyValue.dismiss_failed)
      this.skipTarget.textContent = this.copyValue.dismiss_failed
    } finally {
      this.busy = false
      this.setSending(false)
    }
  }

  // Gone for this page: slides back down, then out of the document. Focus is never left on something that disappears.
  leaveForNow() {
    const hadFocus = this.element.contains(document.activeElement) || document.activeElement === document.body
    this.element.classList.add("nps-ask--leaving")
    this.later(() => {
      this.element.hidden = true
      document.documentElement.style.removeProperty("--nps-clear")
      if (!hadFocus) return

      const heading = document.querySelector("main h1, main h2") || document.getElementById("main")
      if (!heading) return
      if (!heading.hasAttribute("tabindex")) heading.setAttribute("tabindex", "-1")
      heading.focus({ preventScroll: true })
    }, this.wait(450))
  }

  // ---- words ----

  // What Orpheus says in the bubble instead of the question.
  say(text) {
    this.thanksTarget.textContent = text
    this.thanksTarget.hidden = false
    this.askTarget.hidden = true
  }

  announce(text) {
    this.liveTarget.textContent = ""
    // A change of text is what screen readers announce: clear first, then set on the next frame.
    requestAnimationFrame(() => { this.liveTarget.textContent = text })
  }

  headers() {
    return { Accept: "application/json", "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content || "" }
  }

  wait(ms) {
    return this.reduced ? 0 : ms
  }

  later(fn, ms) {
    this.timers.push(setTimeout(fn, ms))
  }
}
