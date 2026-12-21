import { Controller } from "@hotwired/stimulus"

// The approved-hours slider, drawn as one thick bar: orange up to the AI time, green up to the art time, blue from there to the handle and white after it
// up to everything coded. Blue notches at 25, 50 and 75% of the most the limits allow, a faint "AI max" at a third of the hours, and a marker where the cut
// puts the most. Three handles: the blue one is the approved hours; the orange one is the AI time and only drags up from Hackatime's figure (a text box then
// asks what looked AI-generated); the green one is the art time and drags both ways. Where the two sit together (no art time) a press cannot say which was meant,
// so the first movement decides: left takes the AI handle down while it has room, right takes the art handle up while it has room. The orange and green figures are saved as they are let go and the server
// answers with the cap and the deflation reason (Ships::Limits, the Savepoint rules); while dragging, the same rules are worked out here.
// The blue handle counts steps (0.25 h, or finer on a short ship: Ships::Config#step_seconds_for) from one up to the most allowed; the hidden field is what the form sends (empty = all the hours allowed).
export default class extends Controller {
  static targets = ["range", "notches", "field", "output", "reason", "reasonInput", "note", "aiReason", "aiReasonInput"]
  static values = { claimed: Number, top: Number, ai: Number, art: Number, artAllowed: Number, step: Number, capLabel: String, hackatimeAi: Number, hackatimeArt: Number, lapseRecorded: Number, lapseCut: Number, lapseCoding: Number, url: String, editable: Boolean }

  connect() {
    this.aiHours = this.aiValue
    this.generated = this.reasonInputTarget.value
    this.edited_ = false
    this.artHours = this.artValue
    this.lapseCut = this.lapseCutValue
    this.lapseCoding = this.lapseCodingValue
    // The art figure before any Lapse is taken out of it (what the server stores as art_hours): Hackatime's, or the reviewer's own. It changes only when the
    // reviewer moves the art handle, never from a server answer, so the Lapse bars can be dragged back and forth without it drifting.
    this.grossArt = this.artHours + this.lapseCut + this.lapseCoding
    this.saving = false
    this.saveAgain = false
    this.saveRequested = 0
    this.cut = { ai: false, art: false }
    this.limit = this.hasTopValue && this.topValue > 0 ? Math.min(this.topValue, this.claimedValue) : this.claimedValue
    this.cut = { ai: this.capLabelValue.includes("AI"), art: this.capLabelValue.includes("art") }
    this.onMove = (event) => this.dragMove(event)
    this.onUp = (event) => this.dragEnd(event)
    this.notchesTarget.addEventListener("pointerdown", (event) => this.dragStart(event))
    this.layout()
    const start = parseFloat(this.fieldTarget.value)
    this.rangeTarget.value = start > 0 && start < this.limit ? this.clamp(Math.round(start / this.stepValue)) : this.last
    this.render()
    // The panel is hidden until the checks pass and the width changes with the window: labels are placed again whenever the bar's size changes.
    this.observer = new ResizeObserver(() => this.fit())
    this.observer.observe(this.notchesTarget)
  }

  disconnect() { this.observer?.disconnect() }

  // Everything that depends on the cap: the handle's range, the notches, the drawing.
  layout() {
    this.full = Math.max(2, Math.ceil(this.claimedValue / this.stepValue - 1e-9))
    this.last = Math.min(this.full, Math.max(1, Math.ceil(this.limit / this.stepValue - 1e-9)))
    this.rangeTarget.min = 1
    this.rangeTarget.max = this.full
    this.rangeTarget.step = 1
    this.notches = [25, 50, 75].map((percent) => ({ percent, hours: this.limit * percent / 100, index: this.clamp(Math.round(this.limit * percent / 100 / this.stepValue)) }))
    this.draw()
    this.fit()
  }

  clamp(index) { return Math.min(this.last, Math.max(1, index)) }
  hours(index) { return index >= this.last ? this.limit : index * this.stepValue }
  text(hours) { return `${Number(hours.toFixed(2))}h` }
  // Where an amount of hours sits along the bar, 0 to 1, on the same scale as the handle.
  at(hours) { return Math.min(1, Math.max(0, (hours / this.stepValue - 1) / Math.max(1, this.full - 1))) }
  atIndex(index) { return (Math.min(index, this.full) - 1) / Math.max(1, this.full - 1) }
  // And back: the hours at a place along the bar.
  hoursAt(fraction) { return (Math.min(1, Math.max(0, fraction)) * Math.max(1, this.full - 1) + 1) * this.stepValue }

  // The limits as Ships::Limits works them out, in hours (the server's answer replaces this when a handle is let go).
  work(ai, art) {
    const coded = this.claimedValue
    ai = Math.min(Math.max(ai, this.hackatimeAiValue), coded)
    art = Math.min(Math.max(art, 0), coded - ai - this.lapseCut)
    const coding = coded - art - this.lapseCut
    const cap = Math.max(coding - ai * 2 / 3, 0)
    const artMax = cap * 30 / 70
    const artAllowed = Math.min(art, artMax)
    return { ai, art, most: Math.min(cap + artAllowed, coded), cut: coded - (cap + artAllowed) > 0.05, aiCut: coding - cap > 0.0005, artCut: art - artAllowed > 0.0005 }
  }

  el(className, at, html = "") {
    const node = document.createElement("span")
    node.className = className
    if (at !== undefined) node.style.setProperty("--at", at)
    node.innerHTML = html
    this.notchesTarget.appendChild(node)
    return node
  }

  draw() {
    this.notchesTarget.innerHTML = ""
    const ai = this.aiHours
    const art = this.artHours
    this.artEnd = ai + art
    const label = [ this.cut.ai ? "AI" : null, this.cut.art ? "art" : null ].filter(Boolean).join(" + ") || "AI"
    this.el("hours-slider__bar")
    if (ai > 0) this.segment("hours-slider__seg hours-slider__seg--ai", 0, this.at(ai))
    if (art > 0) this.segment("hours-slider__seg hours-slider__seg--art", this.at(ai), this.at(this.artEnd))
    this.fill = this.segment("hours-slider__seg hours-slider__seg--fill", 0, 0)
    this.el("hours-slider__tick hours-slider__tick--end", 1, `<b>${this.text(this.claimedValue)}<small>100%</small></b>`)
    this.notches.forEach((notch) => this.el("hours-slider__tick hours-slider__tick--notch", this.atIndex(notch.index), `<b>${this.text(notch.hours)}<small>${notch.percent}%</small></b>`).dataset.index = notch.index)
    // Two handles with the same figure close together share one label.
    const merged = this.text(ai) === this.text(art) && Math.abs(this.at(ai) - this.at(this.artEnd)) < 0.06
    this.el("hours-slider__handle hours-slider__handle--ai", this.at(ai), `<b>${merged ? "AI · art" : "AI"}<small>${this.text(ai)}</small></b>`).dataset.handle = "ai"
    this.el("hours-slider__handle hours-slider__handle--art", this.at(this.artEnd), merged ? "" : `<b>art<small>${this.text(art)}</small></b>`).dataset.handle = "art"
    if (ai > 0) this.el("hours-slider__tick hours-slider__tick--third", this.at(this.claimedValue / 3), `<b>${this.text(this.claimedValue / 3)}<small>33%</small><small>AI max</small></b>`)
    if (this.limit < this.claimedValue - 0.005) this.el("hours-slider__tick hours-slider__tick--cap", this.atIndex(this.last), `<b>${this.text(this.limit)}<small>${label}</small></b>`)
  }

  // The track is only as tall as the lowest label, so no gap is left before what follows.
  fit() {
    const track = this.element.querySelector(".hours-slider__track")
    if (!track.offsetParent) return
    this.spread()
    const top = track.getBoundingClientRect().top
    const bottoms = [...this.notchesTarget.querySelectorAll("b")].map((b) => b.getBoundingClientRect().bottom - top)
    if (bottoms.length) track.style.height = `${Math.ceil(Math.max(...bottoms)) + 6}px`
  }

  // No two labels overlap: they are placed in order of importance, and one that would sit on another is moved down below it.
  spread() {
    const rank = (b) => { const c = b.parentElement.className; return c.includes("--end") ? 0 : c.includes("--notch") ? 1 : c.includes("--cap") ? 2 : c.includes("handle--ai") ? 3 : c.includes("handle--art") ? 4 : 5 }
    const labels = [...this.notchesTarget.querySelectorAll("b")].sort((a, b) => rank(a) - rank(b))
    labels.forEach((b) => { b.style.top = ""; b.style.left = "" })
    // Every label stays inside the bar's box: one that would stick out at either end is shifted in.
    const box = this.notchesTarget.getBoundingClientRect()
    labels.forEach((b) => {
      const r = b.getBoundingClientRect()
      const shift = r.left < box.left ? box.left - r.left : r.right > box.right ? box.right - r.right : 0
      if (shift) b.style.left = `calc(50% + ${shift}px)`
    })
    const placed = []
    labels.forEach((b) => {
      for (let tries = 0; tries < 8; tries++) {
        const r = b.getBoundingClientRect()
        const hit = placed.find((p) => r.left < p.right + 4 && r.right > p.left - 4 && r.top < p.bottom && r.bottom > p.top)
        if (!hit) break
        b.style.top = `${(parseFloat(getComputedStyle(b).top) || 0) + hit.bottom - r.top + 1}px`
      }
      placed.push(b.getBoundingClientRect())
    })
  }

  segment(className, from, to) {
    const node = this.el(className)
    node.style.setProperty("--from", from)
    node.style.setProperty("--to", to)
    node.toggleAttribute("data-first", from <= 0)
    return node
  }

  // --- the orange and green handles ---

  dragStart(event) {
    if (event.button > 0) return
    const grabbed = event.target.closest("[data-handle]")
    const box = this.notchesTarget.getBoundingClientRect()
    const tw = this.trackHandleWidth()
    // The blue handle is on top: a press on it (or on the bar itself) moves it, even where the orange or green handle sits beneath.
    const blueAt = box.left + tw / 2 + this.atIndex(parseInt(this.rangeTarget.value, 10)) * (box.width - tw)
    const onBlue = Math.abs(event.clientX - blueAt) <= tw / 2 + 3
    if (!onBlue && !grabbed && !event.target.closest(".hours-slider__bar, .hours-slider__seg")) return
    if (!onBlue && grabbed && !this.editableValue) return
    event.preventDefault()
    this.dragging = onBlue || !grabbed ? "blue" : grabbed.dataset.handle
    this.moved = false
    // The orange and green handles together: the first real movement picks the one to drag.
    const together = Math.abs(this.at(this.aiHours) - this.at(this.artEnd)) * (box.width - tw) < 3
    if (this.dragging !== "blue" && together) { this.dragging = "either"; this.pressedAt = event.clientX }
    if (this.dragging === "blue") this.dragBlue(event)
    this.notchesTarget.setPointerCapture?.(event.pointerId)
    this.notchesTarget.addEventListener("pointermove", this.onMove)
    this.notchesTarget.addEventListener("pointerup", this.onUp)
    this.notchesTarget.addEventListener("pointercancel", this.onUp)
  }

  dragMove(event) {
    if (!this.dragging) return
    if (this.dragging === "blue") return this.dragBlue(event)
    if (this.dragging === "either") {
      const moved = event.clientX - this.pressedAt
      if (Math.abs(moved) < 2) return
      const canLower = this.aiHours - this.hackatimeAiValue >= 0.01
      const canGrow = this.claimedValue - this.aiHours - this.lapseCut > 0.0005
      this.dragging = moved < 0 ? (canLower ? "ai" : "art") : (canGrow ? "art" : "ai")
    }
    this.moved = true
    const box = this.notchesTarget.getBoundingClientRect()
    const width = box.width - this.trackHandleWidth()
    const fraction = (event.clientX - box.left - this.trackHandleWidth() / 2) / width
    // The bar starts at one step, so its far left end is zero hours. Figures go in 0.05 h, or in the step itself where that is finer (a short ship).
    const perHour = Math.max(20, Math.round(1 / this.stepValue))
    const tolerance = Math.min(0.04, this.stepValue * 2)
    let hours = fraction <= 0 ? 0 : Math.round(this.hoursAt(fraction) * perHour) / perHour
    if (this.dragging === "ai") {
      if (Math.abs(hours - this.hackatimeAiValue) < tolerance) hours = this.hackatimeAiValue
      this.setFigures(hours, this.artHours)
    } else {
      let art = hours - this.aiHours
      if (Math.abs(art - this.hackatimeArtValue) < tolerance) art = this.hackatimeArtValue
      this.setFigures(this.aiHours, art)
    }
    // What the reviewer set is the new base for the art figure (net art plus the Lapse taken out of it).
    this.grossArt = this.artHours + this.lapseCut + this.lapseCoding
  }

  dragEnd(event) {
    if (!this.dragging) return
    const was = this.dragging
    this.dragging = null
    this.notchesTarget.releasePointerCapture?.(event.pointerId)
    this.notchesTarget.removeEventListener("pointermove", this.onMove)
    this.notchesTarget.removeEventListener("pointerup", this.onUp)
    this.notchesTarget.removeEventListener("pointercancel", this.onUp)
    // A press with no movement changes nothing, so nothing is saved.
    if (was !== "blue" && this.moved) this.save()
  }

  // The blue handle follows the pointer in steps (the range input underneath only takes the keyboard).
  dragBlue(event) {
    const box = this.notchesTarget.getBoundingClientRect()
    const tw = this.trackHandleWidth()
    const hours = this.hoursAt((event.clientX - box.left - tw / 2) / (box.width - tw))
    this.rangeTarget.value = this.clamp(Math.round(hours / this.stepValue))
    this.move()
  }

  trackHandleWidth() { return parseFloat(getComputedStyle(this.element).getPropertyValue("--tw")) * parseFloat(getComputedStyle(document.documentElement).fontSize) || 14 }

  // New AI and art figures: the cap, the bar and the approved hours (the blue handle goes to the new most, as the form sends) follow at once.
  setFigures(ai, art) {
    const work = this.work(ai, art)
    this.aiHours = work.ai
    this.artHours = work.art
    this.limit = work.most
    this.cut = { ai: work.aiCut, art: work.artCut }
    this.layout()
    this.rangeTarget.value = this.last
    this.showAiReason()
    this.render()
  }

  // The Lapse check changed how much Lapse counts and how much of it was coding. The art figure here is net of both, so it moves by the difference.
  lapseChanged(event) {
    const { cut, coding } = event.detail
    this.lapseCut = cut
    this.lapseCoding = coding
    this.setFigures(this.aiHours, Math.max(this.grossArt - cut - coding, 0))
    this.save()
  }

  showAiReason() { if (this.hasAiReasonTarget) this.aiReasonTarget.hidden = !(this.aiHours - this.hackatimeAiValue >= 0.01) }

  saveReason() { this.save() }
  edited() { this.edited_ = true }

  // One save at a time, whoever asks (the handles being let go, the Lapse bars, the Lapse paint): a save asked for while one is out is not sent at once, it goes
  // after it with the figures as they are by then, so the server writes in the order the reviewer moved things. An answer is used only when no newer save has
  // been asked for since its request went out (and no handle is being dragged), so the handles, the cap and the reason never jump back to older figures.
  async save() {
    if (!this.hasUrlValue || !this.urlValue) return
    this.saveRequested += 1
    if (this.saving) { this.saveAgain = true; return }
    this.saving = true
    try {
      do {
        this.saveAgain = false
        await this.send(this.saveRequested)
      } while (this.saveAgain)
    } finally {
      this.saving = false
    }
  }

  async send(request) {
    const art = Math.min(this.grossArt, Math.max(this.claimedValue - this.aiHours, 0))
    const body = new URLSearchParams({ ai_hours: this.aiHours, art_hours: art })
    if (this.lapseRecordedValue > 0) { body.set("lapse_hours", Math.max(this.lapseRecordedValue - this.lapseCut, 0)); body.set("lapse_coding_hours", this.lapseCoding) }
    if (this.hasAiReasonInputTarget) body.set("ai_reason", this.aiReasonInputTarget.value)
    try {
      const response = await fetch(this.urlValue, { method: "PATCH", headers: { "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content || "", Accept: "application/json" }, body })
      const answer = await response.json()
      if (request !== this.saveRequested || this.dragging) return
      if (!response.ok) return this.say(answer.error || "Not saved")
      this.aiHours = answer.ai
      this.artHours = answer.art
      this.limit = answer.most
      this.cut = { ai: answer.ai_cut, art: answer.art_cut }
      this.layout()
      this.rangeTarget.value = this.last
      this.showAiReason()
      this.say("")
      this.generated = answer.cut ? answer.reason : ""
      // The sentence the limits make goes into the box as its value, kept current as the handles move until the reviewer edits it.
      if (!this.edited_ || !this.reasonInputTarget.value.trim()) {
        this.reasonInputTarget.value = this.generated
        this.edited_ = false
        this.reasonInputTarget.dispatchEvent(new Event("input", { bubbles: true }))
      }
      this.render()
      this.element.dispatchEvent(new CustomEvent("hours-slider:saved", { bubbles: true }))
    } catch (error) {
      if (request === this.saveRequested) this.say("Not saved: check your connection")
    }
  }

  say(text) {
    if (!this.hasNoteTarget) return
    this.noteTarget.textContent = text
    this.noteTarget.hidden = !text
  }

  // --- the blue handle ---

  // Dragging: stay on a notch when within about 3% of the track, otherwise move freely in steps. The handle never passes the most allowed.
  move() {
    const value = Math.min(parseInt(this.rangeTarget.value, 10), this.last)
    this.rangeTarget.value = value
    const near = this.notches.find((notch) => Math.abs(notch.index - value) <= Math.max(0, Math.round(this.full * 0.03)))
    if (near) this.rangeTarget.value = near.index
    this.render()
  }

  settle() { this.render() }

  render() {
    const index = parseInt(this.rangeTarget.value, 10)
    const all = index >= this.last
    const hours = this.hours(index)
    const value = all ? "" : String(Number(hours.toFixed(2)))
    const changed = this.fieldTarget.value !== value
    this.fieldTarget.value = value
    this.outputTarget.textContent = this.text(hours)
    // At the cap the orange marker below already says the same hours, so the figure is shown once.
    this.outputTarget.hidden = all && this.limit < this.claimedValue - 0.005
    this.outputTarget.style.setProperty("--at", this.atIndex(index))
    const handle = this.atIndex(index)
    this.rangeTarget.style.setProperty("--fill", `${handle * 100}%`)
    this.fill.style.setProperty("--from", Math.min(this.at(this.artEnd), handle))
    this.fill.toggleAttribute("data-first", Math.min(this.at(this.artEnd), handle) <= 0)
    this.fill.style.setProperty("--to", handle)
    this.rangeTarget.setAttribute("aria-valuetext", `${this.text(hours)} (${Math.round(hours / this.claimedValue * 100)}%)`)
    this.notchesTarget.querySelectorAll(".hours-slider__tick--notch").forEach((el) => el.classList.toggle("is-passed", parseInt(el.dataset.index, 10) <= index))
    const show = !all || this.limit < this.claimedValue - 0.005
    this.reasonTarget.hidden = !show
    this.reasonInputTarget.required = show
    this.fit()
    if (changed) this.fieldTarget.dispatchEvent(new Event("input", { bubbles: true }))
  }
}
