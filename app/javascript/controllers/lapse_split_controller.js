import { Controller } from "@hotwired/stimulus"

// The Lapse check's slider: the recorded Lapse hours as one bar with two handles. Left of the first handle is art (the default for Lapse), between the
// two is coding, right of the second does not count. It tells the hours slider (lapse-split:change on the window), which saves the two figures and
// works out the cap.
export default class extends Controller {
  static targets = ["art", "counted", "summary", "artLabel", "codingLabel"]
  static values = { recorded: Number, cut: Number, coding: Number }

  connect() {
    const counted = this.recordedValue - this.cutValue
    this.artTarget.value = this.round(counted - this.codingValue)
    this.countedTarget.value = this.round(counted)
    this.draw()
  }

  // `event.target` is the handle being moved: the art handle pushes the counted one along and the counted handle stops at the art one.
  change(event) {
    let art = parseFloat(this.artTarget.value) || 0
    let counted = parseFloat(this.countedTarget.value) || 0
    if (event.target === this.artTarget) counted = Math.max(counted, art)
    else art = Math.min(art, counted)
    this.artTarget.value = art
    this.countedTarget.value = counted
    this.cutValue = this.recordedValue - counted
    this.codingValue = counted - art
    this.draw()
    window.dispatchEvent(new CustomEvent("lapse-split:change", { detail: { cut: this.cutValue, coding: this.codingValue } }))
  }

  draw() {
    const total = this.recordedValue || 1
    const counted = this.recordedValue - this.cutValue
    const art = counted - this.codingValue
    this.element.style.setProperty("--art", art / total)
    this.element.style.setProperty("--counted", counted / total)
    const text = (hours) => `${this.round(hours)} h`
    this.label(this.artLabelTarget, text(art), "art")
    this.label(this.codingLabelTarget, text(this.codingValue), "coding")
    this.summaryTarget.textContent = this.cutValue > 0.004 ? `Not counted ${text(this.cutValue)}.` : ""
    this.summaryTarget.hidden = !this.summaryTarget.textContent
    // The two numbers sit under their handles; when the handles are close the second one drops a line so they never overlap.
    const track = this.artTarget.parentElement.clientWidth || 1
    this.codingLabelTarget.classList.toggle("lapse-split__value--low", (counted - art) / total * track < 110)
  }

  // The hours with their name under them, the way the approved-hours slider labels its handles.
  label(node, hours, name) {
    const small = document.createElement("small")
    small.textContent = name
    node.replaceChildren(hours, small)
  }

  round(hours) { return Math.round(hours * 100) / 100 }
}
