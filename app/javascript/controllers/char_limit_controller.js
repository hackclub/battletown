import { Controller } from "@hotwired/stimulus"

// A small "11/500" counter in the corner of a limited box, shown only when the end is near (the box itself stops at its limit).
export default class extends Controller {
  static targets = ["field", "count"]

  connect() { this.update() }

  update() {
    const field = this.fieldTarget
    const max = field.maxLength
    const length = field.value.length
    const near = max > 0 && length >= Math.max(max - 50, Math.floor(max * 0.9))
    this.countTarget.hidden = !near
    this.countTarget.textContent = near ? `${length}/${max}` : ""
  }
}
