import { Controller } from "@hotwired/stimulus"

// The approved-hours slider. The range counts steps (0.25 h) from one step up to everything coded; the last stop is the exact coded time, which may sit
// between steps. Notches at 25, 50, 75 and 100% label hours over percent, the handle snaps to one when it is near it, and the hidden field is what the
// form sends (empty = all the coded time, so no rounding ever leaks into the seconds).
export default class extends Controller {
  static targets = ["range", "notches", "field", "output", "reason", "reasonInput"]
  static values = { claimed: Number, top: Number, ai: Number, art: Number, artAllowed: Number, step: Number }

  // The most the limits allow (AI coding counts at a third); the whole claimed time when nothing is cut.
  get limit() { return this.hasTopValue && this.topValue > 0 ? Math.min(this.topValue, this.claimedValue) : this.claimedValue }

  connect() {
    // The track always runs over everything coded; the handle stops at the most the AI limit allows (this.last), and the notches are worked out on that most.
    this.full = Math.max(1, Math.ceil(this.claimedValue / this.stepValue - 1e-9))
    this.last = Math.min(this.full, Math.max(1, Math.ceil(this.limit / this.stepValue - 1e-9)))
    this.rangeTarget.min = 1
    this.rangeTarget.max = this.full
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

  at(index) { return (Math.min(index, this.full) - 1) / Math.max(1, this.full - 1) }

  drawNotches() {
    const span = Math.max(1, this.full - 1)
    this.notchesTarget.innerHTML = ""
    if (this.hasAiValue && (this.aiValue > 0 || this.artValue > 0) && this.limit < this.claimedValue) this.drawAi()
    for (const notch of this.notches) {
      const el = document.createElement("span")
      el.className = "hours-slider__notch"
      el.dataset.index = notch.index
      el.style.setProperty("--at", (notch.index - 1) / span)
      if (notch.percent === 100 && this.limit < this.claimedValue) { el.classList.add("is-top"); el.querySelector("small")?.remove() }
      el.innerHTML = `<i></i><b>${this.text(notch.percent === 100 ? this.limit : this.hours(notch.index))}<small>${notch.percent}%</small></b>`
      this.notchesTarget.appendChild(el)
    }
  }

  // The AI time as an orange block from the left, a faint marker where a third of everything coded sits (more AI than that is a rejection), and the most the limit allows.
  drawAi() {
    const block = document.createElement("span")
    block.className = "hours-slider__ai-block"
    block.style.setProperty("--to", this.at(Math.max(1, Math.round(this.aiValue / this.stepValue))))
    block.innerHTML = `<b>AI<small>${this.text(this.aiValue)}</small></b>`
    this.notchesTarget.appendChild(block)
    if (this.hasArtValue && this.artValue > 0) {
      const from = Math.max(1, Math.round(this.aiValue / this.stepValue))
      const region = document.createElement("span")
      region.className = "hours-slider__art-region"
      region.style.setProperty("--from", this.at(from))
      region.style.setProperty("--to", this.at(Math.max(from, Math.round((this.aiValue + this.artValue) / this.stepValue))))
      this.notchesTarget.appendChild(region)
      const cap = document.createElement("span")
      cap.className = "hours-slider__art-cap"
      cap.style.setProperty("--at", this.at(Math.max(1, Math.round((this.aiValue + this.artAllowedValue) / this.stepValue))))
      cap.innerHTML = `<i></i><b>art<small>${this.text(this.artAllowedValue)}</small></b>`
      this.notchesTarget.appendChild(cap)
    }
    const third = document.createElement("span")
    third.className = "hours-slider__ai-max"
    third.style.setProperty("--at", this.at(Math.max(1, Math.round(this.claimedValue / 3 / this.stepValue))))
    third.innerHTML = `<i></i><b>${this.text(this.claimedValue / 3)}<small>AI max</small></b>`
    this.notchesTarget.appendChild(third)
  }

  // Dragging: stay on a notch when within about 3% of the track, otherwise move freely in steps.
  move() {
    let value = Math.min(parseInt(this.rangeTarget.value, 10), this.last)
    this.rangeTarget.value = value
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
    this.rangeTarget.style.setProperty("--fill", `${this.at(index) * 100}%`)
    this.rangeTarget.setAttribute("aria-valuetext", `${this.text(hours)} (${Math.round(hours / this.claimedValue * 100)}%)`)
    this.notchesTarget.querySelectorAll(".hours-slider__notch").forEach((el) => el.classList.toggle("is-passed", parseInt(el.dataset.index, 10) <= index))
    this.reasonTarget.hidden = all
    this.reasonInputTarget.required = !all
    if (changed) this.fieldTarget.dispatchEvent(new Event("input", { bubbles: true }))
  }
}
