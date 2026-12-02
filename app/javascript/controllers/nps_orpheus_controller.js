import { Controller } from "@hotwired/stimulus"

// Orpheus, the in-app survey prompt (app/views/nps/_orpheus.html.erb; words in config/nps_copy.yml; styles in nps.css).
//
// A small mascot peeks up from the bottom-right corner of the page with a speech bubble. It is never modal: nothing takes focus by itself,
// the page behind keeps working, and Escape does nothing (the dialog is opened with show(), not showModal(), so it is not a trap). What it
// does: perk up when the pointer comes near, open a small dialog when pressed (the 0 to 10 scale and two optional questions), be sent away
// ("Not now", Delete or Backspace, or dragged off the bottom edge: one server write that lets the clock run for the next round), and after an
// answer say thanks and leave. On a phone the mascot is replaced by a strip of the eleven numbers (CSS), whose numbers open the same dialog.
//
// The server decides on every page whether Orpheus is there at all, so nothing here survives a visit except a localStorage note that lets
// another open tab hide it at once. Closing the dialog or leaving the page is NOT a dismissal and stores nothing. Motion is skipped for
// prefers-reduced-motion (the CSS transitions are zeroed there too, so the waits below are zero as well). The content security policy has
// no inline styles: everything moves through classes and CSSOM transforms.
const PERK_RADIUS = 260 // px: how near the pointer must come before Orpheus perks up
const DRAG_START = 6 // px of movement before a press becomes a drag
const SHOO_ZONE = 32 // px from the bottom of the window: letting go this low sends Orpheus away
const SHOO_DISTANCE = 40 // px the drag must have gone down, so a press at the bottom edge is not a dismissal
const PLEAD_EVERY = 1100 // ms between the lines Orpheus pleads with while dragged
const EDGE_NEAR = 330 // px from the bottom edge where the lines turn desperate

export default class extends Controller {
  static targets = ["mascot", "talk", "art", "say", "cta", "strip", "stripBody", "stripThanks", "dialog", "form", "error", "live"]
  static values = { url: String, dismissUrl: String, store: String, copy: Object, avoid: String }

  connect() {
    this.reduced = matchMedia("(prefers-reduced-motion: reduce)").matches
    this.perk = 0
    this.busy = false
    this.dragging = false
    this.pointer = null
    this.source = "orpheus"
    this.opener = null
    this.timers = []
    // Never inside a frame; not when another tab already answered or sent Orpheus away for this prompt; and out of the way of any other pop-up.
    if (window.top !== window || this.closedElsewhere()) return

    this.element.hidden = false
    this.chooseLine()
    this.watchDialogs()
    this.lift()
    this.onResize = () => this.lift()
    window.addEventListener("resize", this.onResize)
    // Slide up from the edge: the class is added a frame after the first paint, so the transition has something to start from.
    this.frame = requestAnimationFrame(() => this.frame = requestAnimationFrame(() => this.element.classList.add("nps-ask--in")))
  }

  disconnect() {
    cancelAnimationFrame(this.frame)
    cancelAnimationFrame(this.perkFrame)
    this.timers.forEach((timer) => clearTimeout(timer))
    this.observer?.disconnect()
    if (this.onResize) window.removeEventListener("resize", this.onResize)
  }

  // ---- showing and hiding ----

  // A different line from the one this tab showed last (the server picked one at random, which can repeat).
  chooseLine() {
    const lines = this.copyValue.bubble || []
    let last = null
    try { last = window.sessionStorage.getItem("battletown-nps-line") } catch { /* private mode */ }
    const fresh = lines.filter((line) => line.say !== last)
    this.currentLine = this.pickLine(fresh.length ? fresh : lines) || null
    if (!this.currentLine) return

    this.speak(this.currentLine)
    try { window.sessionStorage.setItem("battletown-nps-line", this.currentLine.say) } catch { /* private mode */ }
  }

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
    this.closeDialog({ restore: false })
    this.element.hidden = true
  }

  hide() {
    this.closeDialog({ restore: false })
    this.element.hidden = true
  }

  // A modal pop-up elsewhere on the page (the free sticker, the guide question, an item) is the page's own business: Orpheus steps aside while it is open.
  watchDialogs() {
    const other = () => Array.from(document.querySelectorAll("dialog[open]")).some((dialog) => !this.element.contains(dialog))
    const sync = () => this.element.classList.toggle("nps-ask--away", other())
    sync()
    this.observer = new MutationObserver(sync)
    this.observer.observe(document.body, { attributes: true, attributeFilter: ["open"], subtree: true })
  }

  // On the dashboard the next-step band holds the page's own controls. Where Orpheus would stand on top of one of them (a narrow window),
  // it moves up to stand on the band instead. Measured with the mascot at its resting place, so the answer does not flip back and forth.
  lift() {
    if (!this.avoidValue || !this.hasMascotTarget) return

    this.mascotTarget.style.removeProperty("--nps-lift")
    const band = document.querySelector(this.avoidValue)
    if (!band || getComputedStyle(this.mascotTarget).display === "none") return

    this.element.classList.add("nps-ask--measure") // at rest and not mid-slide, for this one forced layout
    const box = this.mascotTarget.getBoundingClientRect()
    this.element.classList.remove("nps-ask--measure")
    const controls = band.querySelectorAll("a, button, input, select, textarea, summary")
    const covers = Array.from(controls).some((control) => {
      const rect = control.getBoundingClientRect()
      return rect.width > 0 && rect.height > 0 && rect.left < box.right && rect.right > box.left && rect.top < box.bottom && rect.bottom > box.top
    })
    if (covers) this.mascotTarget.style.setProperty("--nps-lift", `${Math.max(0, window.innerHeight - band.getBoundingClientRect().top + 8)}px`)
  }

  // ---- the perk: Orpheus leans toward the pointer ----

  near(event) {
    if (event.pointerType === "touch") return
    this.pointer = { x: event.clientX, y: event.clientY }
    this.startPerk()
  }

  far() {
    this.pointer = null
    this.startPerk()
  }

  wake() {
    this.startPerk()
  }

  startPerk() {
    if (!this.perkFrame) this.perkFrame = requestAnimationFrame(() => this.tick(performance.now()))
  }

  tick(now) {
    this.perkFrame = null
    const target = this.perkTarget()
    const rate = target > this.perk ? 140 : 280
    const step = this.lastTick ? Math.min(1, (now - this.lastTick) / rate) : 1
    this.lastTick = now
    this.perk += (target - this.perk) * step
    if (Math.abs(target - this.perk) < 0.01) this.perk = target

    if (!this.dragging) {
      this.artTarget.style.transform = this.perk > 0 ? `translateY(${(-0.4 * this.perk).toFixed(3)}rem) rotate(${(-7 * this.perk).toFixed(2)}deg) scale(${(1 + 0.08 * this.perk).toFixed(3)})` : ""
    }
    if (this.perk !== target) this.perkFrame = requestAnimationFrame((time) => this.tick(time))
    else this.lastTick = null
  }

  perkTarget() {
    if (this.reduced || this.busy || this.dragging || this.dialogTarget.open || this.element.hidden) return 0
    if (this.talkTarget.matches(":focus-visible")) return 1
    if (!this.pointer) return 0

    const box = this.artTarget.getBoundingClientRect()
    const dx = this.pointer.x - (box.left + box.width / 2)
    const dy = this.pointer.y - (box.top + box.height / 2)
    const distance = Math.hypot(dx, dy)
    const inner = box.width / 2
    if (distance <= inner) return 1
    if (distance >= PERK_RADIUS) return 0
    return ((PERK_RADIUS - distance) / (PERK_RADIUS - inner)) ** 2
  }

  // ---- the drag: the playful way to send Orpheus away ----

  press(event) {
    if (event.button !== 0 || this.busy) return
    this.armed = { x: event.clientX, y: event.clientY, id: event.pointerId }
    this.dragged = false
    try { this.talkTarget.setPointerCapture(event.pointerId) } catch { /* no active pointer to capture: the moves still reach the button while over it */ }
    this.moveHandler = (move) => this.drag(move)
    this.upHandler = (up) => this.drop(up)
    this.talkTarget.addEventListener("pointermove", this.moveHandler)
    this.talkTarget.addEventListener("pointerup", this.upHandler)
    this.talkTarget.addEventListener("pointercancel", this.upHandler)
  }

  drag(event) {
    if (!this.armed) return
    const dx = event.clientX - this.armed.x
    const dy = event.clientY - this.armed.y
    if (!this.dragging) {
      if (Math.hypot(dx, dy) < DRAG_START) return
      this.dragging = true
      this.dragged = true
      this.element.classList.add("nps-ask--dragging")
      this.artTarget.style.transform = ""
      this.pleadTimer = setInterval(() => this.plead(), PLEAD_EVERY)
      this.plead()
    }
    this.latest = event
    this.mascotTarget.style.transform = `translate(${dx}px, ${dy}px) rotate(${Math.max(-12, Math.min(12, dx / 20))}deg)`
  }

  plead() {
    const nearEdge = this.latest && window.innerHeight - this.latest.clientY < EDGE_NEAR
    const lines = (nearEdge ? this.copyValue.desperate : this.copyValue.plead) || []
    if (lines.length) this.speak(lines[Math.floor(Math.random() * lines.length)])
  }

  drop(event) {
    const armed = this.armed
    this.armed = null
    this.talkTarget.removeEventListener("pointermove", this.moveHandler)
    this.talkTarget.removeEventListener("pointerup", this.upHandler)
    this.talkTarget.removeEventListener("pointercancel", this.upHandler)
    try { this.talkTarget.releasePointerCapture(armed?.id) } catch { /* already released */ }
    if (!this.dragging) return

    clearInterval(this.pleadTimer)
    this.dragging = false
    this.element.classList.remove("nps-ask--dragging")
    const shooed = event.type === "pointerup" && armed && event.clientY >= window.innerHeight - SHOO_ZONE && event.clientY - armed.y >= SHOO_DISTANCE
    if (shooed) this.dismiss("shoo")
    else this.springBack()
  }

  springBack() {
    this.element.classList.add("nps-ask--spring")
    this.mascotTarget.style.transform = ""
    this.speak(this.currentLine?.say ?? this.sayTarget.textContent, this.currentLine?.cta)
    this.later(() => this.element.classList.remove("nps-ask--spring"), this.wait(550))
  }

  // ---- opening the dialog ----

  key(event) {
    // Delete or Backspace on Orpheus is the keyboard way to send it away. Escape does nothing at all.
    if (event.key === "Delete" || event.key === "Backspace") {
      event.preventDefault()
      this.dismiss("not_now")
    }
  }

  open(event) {
    if (this.dragged) { // the click that ends a drag is not a press
      this.dragged = false
      event.preventDefault()
      return
    }
    this.source = "orpheus"
    this.opener = this.talkTarget
    this.showDialog()
  }

  // A number of the phone strip: tick it in the form and open the dialog on the optional questions.
  pick(event) {
    const value = event.currentTarget.value
    const radio = this.formTarget.querySelector(`input[type=radio][value="${CSS.escape(value)}"]`)
    if (radio) {
      radio.checked = true
      radio.dispatchEvent(new Event("change", { bubbles: true }))
    }
    this.source = "strip"
    this.opener = event.currentTarget
    this.showDialog({ focus: this.formTarget.querySelector("textarea") })
  }

  showDialog({ focus } = {}) {
    if (this.dialogTarget.open) return
    this.element.classList.add("nps-ask--open")
    this.clearError()
    this.dialogTarget.show()
    this.dialogTarget.scrollTop = 0
    const first = this.formTarget.querySelector("input[type=radio]:checked") || this.formTarget.querySelector("input[type=radio]")
    ;(focus || first)?.focus({ preventScroll: true })
  }

  // Close and Cancel: nothing is stored and Orpheus stays. Focus goes back to what opened the dialog.
  close() {
    this.closeDialog({ restore: true })
  }

  closeDialog({ restore }) {
    if (!this.dialogTarget.open) return
    this.dialogTarget.close()
    this.element.classList.remove("nps-ask--open")
    if (restore && this.opener?.isConnected && this.opener.offsetParent !== null) this.opener.focus({ preventScroll: true })
    this.startPerk()
  }

  // ---- answering ----

  async send(event) {
    const blocked = event.defaultPrevented // required-choice says no number is picked yet
    event.preventDefault()
    if (blocked) return this.showError(this.copyValue.score, this.formTarget.querySelector("input[type=radio]"))
    if (this.busy) return

    this.busy = true
    this.clearError()
    const submit = this.formTarget.querySelector("button[type=submit]")
    submit.disabled = true
    try {
      const body = new URLSearchParams(new FormData(this.formTarget))
      body.set("source", this.source)
      const response = await fetch(this.urlValue, { method: "POST", headers: this.headers(), body, credentials: "same-origin" })
      if (response.status === 201 || response.status === 200) return this.thank()

      const problem = response.status === 422 ? await response.json().catch(() => ({})) : {}
      this.showError(problem.error === "window" ? this.copyValue.stale : (problem.message || this.copyValue.send_failed))
    } catch {
      this.showError(this.copyValue.send_failed)
    } finally {
      this.busy = false
      submit.disabled = false
    }
  }

  thank() {
    this.remember()
    this.formTarget.reset()
    this.formTarget.querySelector("input[type=radio]")?.dispatchEvent(new Event("change", { bubbles: true })) // Send is unavailable again
    this.closeDialog({ restore: true }) // focus stays on the mascot (or strip number) until it leaves, then moves to the page
    this.announce(this.copyValue.sent)
    this.dispatch("thanked")
    const thanks = this.pickLine(this.copyValue.thanks)
    this.speak(thanks)
    this.element.classList.add("nps-ask--thanks")
    if (this.stripTarget.offsetParent !== null) {
      this.stripBodyTarget.hidden = true
      this.stripThanksTarget.textContent = thanks // the live region says it was sent
      this.stripThanksTarget.hidden = false
      this.stripThanksTarget.focus({ preventScroll: true })
    }
    this.later(() => this.leaveForNow(), this.wait(2300))
  }

  showError(message, focus) {
    this.errorTarget.textContent = message
    this.errorTarget.hidden = false
    ;(focus || this.errorTarget).focus?.({ preventScroll: true })
  }

  clearError() {
    this.errorTarget.hidden = true
    this.errorTarget.textContent = ""
  }

  // ---- sending Orpheus away ----

  skip() {
    this.dismiss("not_now")
  }

  async dismiss(via) {
    if (this.busy) return
    this.busy = true
    this.closeDialog({ restore: false })
    this.speak(this.copyValue.not_now)
    // Shooed off the edge: carry on down from where it was let go. Otherwise the class slides it down from its place.
    if (via === "shoo") this.mascotTarget.style.transform += " translateY(16rem)"
    this.element.classList.add("nps-ask--leaving")
    try {
      const response = await fetch(this.dismissUrlValue, { method: "POST", headers: this.headers(), body: new URLSearchParams({ via }), credentials: "same-origin" })
      if (!response.ok) throw new Error("dismiss")
      this.remember()
      this.announce(this.copyValue.gone)
      this.later(() => this.leaveForNow(), this.wait(1750))
    } catch {
      // Nothing was saved: Orpheus comes back so the person can try again.
      this.element.classList.remove("nps-ask--leaving")
      this.mascotTarget.style.transform = ""
      this.speak(this.copyValue.dismiss_failed)
      this.announce(this.copyValue.dismiss_failed)
      this.busy = false
    }
  }

  // Gone for this page. Focus is never left on something that disappears.
  leaveForNow() {
    const hadFocus = this.element.contains(document.activeElement) || document.activeElement === document.body
    this.element.hidden = true
    if (!hadFocus) return

    const heading = document.querySelector("main h1, main h2") || document.getElementById("main")
    if (!heading) return
    if (!heading.hasAttribute("tabindex")) heading.setAttribute("tabindex", "-1")
    heading.focus({ preventScroll: true })
  }

  // ---- words ----

  // The bubble: what Orpheus says and, for a question, the underlined call to action.
  speak(line, cta) {
    const say = typeof line === "string" ? line : line?.say
    this.sayTarget.textContent = say ?? ""
    const call = typeof line === "string" ? cta : line?.cta
    this.ctaTarget.textContent = call ?? ""
    this.ctaTarget.hidden = !call
  }

  pickLine(lines) {
    return lines?.length ? lines[Math.floor(Math.random() * lines.length)] : ""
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
