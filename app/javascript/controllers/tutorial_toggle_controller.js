import { Controller } from "@hotwired/stimulus"

// The tutorial question on the ship form. The explanation and the tutorial link are always in the page (so the form works without JavaScript and
// the server asks for them when the answer is yes); this only shows them while "Yes, I started from one" is picked, makes the explanation
// required then (the browser stops an empty submit, the server still judges the length), and keeps a running character count.
// "Save draft" skips the browser's checks (formnovalidate), so a draft is never blocked here either.
export default class extends Controller {
  static targets = ["choice", "detail", "text", "counter"]
  static values = { min: Number }

  connect() {
    this.sync()
  }

  sync() {
    const yes = this.choiceTargets.some((input) => input.checked && input.value === "true")
    this.detailTarget.hidden = !yes
    if (yes) {
      this.textTarget.setAttribute("required", "")
    } else {
      this.textTarget.removeAttribute("required")
    }
    this.count()
  }

  count() {
    if (!this.hasCounterTarget) return
    const length = this.textTarget.value.replace(/\s+/g, " ").trim().length
    this.counterTarget.textContent = length >= this.minValue ? `${length} so far, enough.` : `${length} so far, ${this.minValue - length} more to go.`
  }
}
