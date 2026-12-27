import { Controller } from "@hotwired/stimulus"
import { reveal } from "controllers/ship_motion"

// The tutorial question on the ship form. The explanation and the tutorial link are always in the page (so the form works without JavaScript and
// the server asks for them when the answer is yes); this only shows them while "Yes, I started from one" is picked, makes the explanation
// required then (the browser stops an empty submit, the server still judges the length), and keeps a running character count. An error line the server sent (no answer, too short) goes as soon as the player answers or types, so the
// page never says "you have 21" above a count that says "221 so far, enough".
// "Save draft" skips the browser's checks (formnovalidate), so a draft is never blocked here either.
export default class extends Controller {
  static targets = ["choice", "detail", "text", "counter", "error"]
  static values = { min: Number }

  connect() {
    this.sync(true)
  }

  // The player picked an answer: the server's "tell us" line (and a "too short" line for a box they no longer need) is out of date.
  choose() {
    this.dropErrors()
    this.sync()
  }

  sync(instant = false) {
    const yes = this.choiceTargets.some((input) => input.checked && input.value === "true")
    reveal(this.detailTarget, yes, { instant })
    if (yes) {
      this.textTarget.setAttribute("required", "")
    } else {
      this.textTarget.removeAttribute("required")
    }
    this.count()
  }

  // Typing in the box: the "you have 21" line the server sent is stale (the live count under the box is the current one). The next submit says the rest.
  typed() {
    this.dropErrors()
    this.count()
  }

  dropErrors() {
    this.errorTargets.forEach((box) => box.remove())
    this.textTarget.removeAttribute("aria-invalid")
    this.textTarget.setAttribute("aria-describedby", "tutorial-own-hint")
  }

  count() {
    if (!this.hasCounterTarget) return
    const length = this.textTarget.value.replace(/\s+/g, " ").trim().length
    this.counterTarget.textContent = length >= this.minValue ? `${length} so far, enough.` : `${length} so far, ${this.minValue - length} more to go.`
  }
}
