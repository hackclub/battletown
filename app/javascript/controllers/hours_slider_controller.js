import { Controller } from "@hotwired/stimulus"

// The approved-hours slider. The range counts steps (0.25 h) from one step up to everything coded; the last stop is the exact coded time, which may sit
// between steps. Notches at 25, 50, 75 and 100% label hours over percent, the handle snaps to one when it is near it, and the hidden field is what the
// form sends (empty = all the coded time, so no rounding ever leaks into the seconds).
export default class extends Controller {
  static targets = ["range", "notches", "field", "output", "reason", "reasonInput"]
  static values = { claimed: Number, top: Number, step: Number }

  // The most the limits allow (AI coding counts at a third); the whole claimed time when nothing is cut.
  get limit() { return this.hasTopValue && this.topValue > 0 ? Math.min(this.topValue, this.claimedValue) : this.claimedValue }

  connect() {
    this.last = Math.max(1, Math.ceil(this.limit / this.stepValue - 1e-9))
    this.rangeTarget.min = 1
    this.rangeTarget.max = this.last
    this.rangeTarget.step = 1
    this.notches = [25, 50, 75, 100].map((percent) => ({ percent, index: this.clamp(Math.round(this.limit * percent / 100 / this.stepValue)) }))
    this.drawNotches()
    const start = parseFloat(this.fieldTarget.value)
    this.rangeTarget.value = start > 0 && start < this.limit ? this.clamp(Math.round(start / this.stepValue)) : this.last
    this.render()
  }

  clamp(index) { return Math.min(this.last, Math.max(1, index)) }
  hours(index) { return index >= this.last ? this.limit : index * this.stepValue }
  text(hours) { return `${Number(hours.toFixed(2))}h` }

  drawNotches() {
    const span = Math.max(1, this.last - 1)
    this.notchesTarget.innerHTML = ""
    for (const notch of this.notches) {
      const el = document.createElement("span")
      el.className = "hours-slider__notch"
      el.dataset.index = notch.index
      el.style.setProperty("--at", (notch.index - 1) / span)
      el.innerHTML = `<i></i><b>${this.text(this.hours(notch.index))}<small>${notch.percent}%</small></b>`
      this.notchesTarget.appendChild(el)
    }
  }

  // Dragging: stay on a notch when within about 3% of the track, otherwise move freely in steps.
  move() {
    const value = parseInt(this.rangeTarget.value, 10)
    const near = this.notches.find((notch) => Math.abs(notch.index - value) <= Math.max(0, Math.round(this.last * 0.03)))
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
    this.outputTarget.textContent = `${this.text(hours)} of ${this.text(this.claimedValue)}`
    this.rangeTarget.style.setProperty("--fill", `${((index - 1) / Math.max(1, this.last - 1)) * 100}%`)
    this.rangeTarget.setAttribute("aria-valuetext", `${this.text(hours)} (${Math.round(hours / this.claimedValue * 100)}%)`)
    this.notchesTarget.querySelectorAll(".hours-slider__notch").forEach((el) => el.classList.toggle("is-passed", parseInt(el.dataset.index, 10) <= index))
    this.reasonTarget.hidden = all
    this.reasonInputTarget.required = !all
    if (changed) this.fieldTarget.dispatchEvent(new Event("input", { bubbles: true }))
  }
}
