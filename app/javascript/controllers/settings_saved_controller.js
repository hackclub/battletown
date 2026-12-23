import { Controller } from "@hotwired/stimulus"

// The "Saved" line under a section of the Settings pop-up (settings/_saved). Saving draws the section's form again, so the button the person pressed is
// gone and focus would be lost: the line takes focus (it is a polite status with tabindex="-1", so it is read out) and scrolls into view if it is not.
// Once something in the form is changed again it goes away, so it never says "Saved" about a change that was not saved.
export default class extends Controller {
  connect() {
    this.element.focus({ preventScroll: true })
    this.element.scrollIntoView({ block: "nearest" })
    this.form = this.element.closest("form")
    this.hide = () => { this.element.hidden = true }
    this.form?.addEventListener("input", this.hide, { once: true })
  }

  disconnect() {
    this.form?.removeEventListener("input", this.hide)
  }
}
