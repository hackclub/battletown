import { Controller } from "@hotwired/stimulus"

// The approved-hours slider, drawn as one thick bar like the sketch: orange up to the AI time, green up to the art time, blue from there to the handle
// and white after it up to everything coded. Blue notches at 25, 50 and 75% of the most the limits allow, a faint "AI max" at a third of the hours, an
// orange marker where the AI cut puts the most, and a grey tick at the end. Only the blue handle moves; the AI and art figures come from Hackatime
// (Ships::Limits, the Savepoint rules). The handle counts steps (0.25 h) from one up to the most allowed; the hidden field is what the form sends
// (empty = all the hours allowed, so no rounding leaks into the seconds).
export default class extends Controller {
  static targets = ["range", "notches", "field", "output", "reason", "reasonInput"]
  static values = { claimed: Number, top: Number, ai: Number, art: Number, artAllowed: Number, step: Number }

  get limit() { return this.hasTopValue && this.topValue > 0 ? Math.min(this.topValue, this.claimedValue) : this.claimedValue }

  connect() {
    this.full = Math.max(2, Math.ceil(this.claimedValue / this.stepValue - 1e-9))
    this.last = Math.min(this.full, Math.max(1, Math.ceil(this.limit / this.stepValue - 1e-9)))
    this.rangeTarget.min = 1
    this.rangeTarget.max = this.full
    this.rangeTarget.step = 1
    this.notches = [25, 50, 75].map((percent) => ({ percent, hours: this.limit * percent / 100, index: this.clamp(Math.round(this.limit * percent / 100 / this.stepValue)) }))
    this.draw()
    const start = parseFloat(this.fieldTarget.value)
    this.rangeTarget.value = start > 0 && start < this.limit ? this.clamp(Math.round(start / this.stepValue)) : this.last
    this.render()
  }

  clamp(index) { return Math.min(this.last, Math.max(1, index)) }
  hours(index) { return index >= this.last ? this.limit : index * this.stepValue }
  text(hours) { return `${Number(hours.toFixed(2))}h` }
  // Where an amount of hours sits along the bar, 0 to 1, on the same scale as the handle.
  at(hours) { return Math.min(1, Math.max(0, (hours / this.stepValue - 1) / Math.max(1, this.full - 1))) }
  atIndex(index) { return (Math.min(index, this.full) - 1) / Math.max(1, this.full - 1) }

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
    const ai = this.hasAiValue ? this.aiValue : 0
    const art = this.hasArtAllowedValue ? this.artAllowedValue : 0
    this.artEnd = ai + art
    this.el("hours-slider__bar")
    if (ai > 0) this.segment("hours-slider__seg hours-slider__seg--ai", 0, this.at(ai))
    if (art > 0) this.segment("hours-slider__seg hours-slider__seg--art", this.at(ai), this.at(this.artEnd))
    this.fill = this.segment("hours-slider__seg hours-slider__seg--fill", 0, 0)
    this.el("hours-slider__tick hours-slider__tick--end", 1, `<b>${this.text(this.claimedValue)}<small>100%</small></b>`)
    this.notches.forEach((notch) => this.el("hours-slider__tick hours-slider__tick--notch", this.atIndex(notch.index), `<b>${this.text(notch.hours)}<small>${notch.percent}%</small></b>`).dataset.index = notch.index)
    if (ai > 0) this.el("hours-slider__handle hours-slider__handle--ai", this.at(ai), `<b>AI<small>${this.text(ai)}</small></b>`)
    if (art > 0) this.el("hours-slider__handle hours-slider__handle--art", this.at(this.artEnd), `<b>art<small>${this.text(art)}</small></b>`)
    if (ai > 0) this.el("hours-slider__tick hours-slider__tick--third", this.at(this.claimedValue / 3), `<b>${this.text(this.claimedValue / 3)}<small>33%</small><small>AI max</small></b>`)
    if (this.limit < this.claimedValue) this.el("hours-slider__tick hours-slider__tick--cap", this.atIndex(this.last), `<b>${this.text(this.limit)}<small>AI</small></b>`)
  }

  segment(className, from, to) {
    const node = this.el(className)
    node.style.setProperty("--from", from)
    node.style.setProperty("--to", to)
    return node
  }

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
    this.outputTarget.style.setProperty("--at", this.atIndex(index))
    const handle = this.atIndex(index)
    this.rangeTarget.style.setProperty("--fill", `${handle * 100}%`)
    this.fill.style.setProperty("--from", Math.min(this.at(this.artEnd), handle))
    this.fill.style.setProperty("--to", handle)
    this.rangeTarget.setAttribute("aria-valuetext", `${this.text(hours)} (${Math.round(hours / this.claimedValue * 100)}%)`)
    this.notchesTarget.querySelectorAll(".hours-slider__tick--notch").forEach((el) => el.classList.toggle("is-passed", parseInt(el.dataset.index, 10) <= index))
    this.reasonTarget.hidden = all
    this.reasonInputTarget.required = !all
    if (changed) this.fieldTarget.dispatchEvent(new Event("input", { bubbles: true }))
  }
}
