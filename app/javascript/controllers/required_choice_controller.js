import { Controller } from "@hotwired/stimulus"

// Keeps a step's Continue button looking and acting unavailable until a required choice is made (a radio picked, or
// at least one day ticked). The inputs stay the source of truth the form submits and the server still validates, so
// without JavaScript Continue simply works and the error box is the fallback.
// The button uses aria-disabled rather than the disabled attribute, so keyboard and screen reader users can still
// reach it and hear it is unavailable, with the step's own sentence ("Choose what you're working toward.") as its
// description (aria-describedby is set in the markup). Pressing it does nothing until a choice is made.
export default class extends Controller {
  static targets = ["input", "submit"]

  connect() {
    this.sync()
  }

  sync(event) {
    const box = event?.target
    if (box?.type === "checkbox" && box.checked && this.inputTargets.includes(box)) {
      // An answer that means "none of these" (value "none") can't be picked with the others.
      this.inputTargets.forEach((other) => {
        if (other !== box && (box.value === "none" || other.value === "none")) other.checked = false
      })
    }
    this.submitTarget.setAttribute("aria-disabled", String(!this.ready))
    // Picking an answer that asks for words ("Other") puts the cursor in its text box.
    if (box?.type === "radio" && box.checked && box.dataset.needsText) document.getElementById(box.dataset.needsText)?.focus({ preventScroll: true })
  }

  guard(event) {
    if (!this.ready) event.preventDefault()
  }

  get ready() {
    return this.inputTargets.some((input) => {
      if (input.type !== "checkbox" && input.type !== "radio") return input.value.trim() !== ""
      if (!input.checked) return false
      // A choice that needs words with it ("Other") counts only once they are typed.
      const words = input.dataset.needsText && document.getElementById(input.dataset.needsText)
      return !words || words.value.trim() !== ""
    })
  }
}
