import { Controller } from "@hotwired/stimulus"

// The address step's dropdown. Shows the preview of the chosen address and enables the submit button only once an address is
// chosen (and shows why it is disabled until then). It never reads or sends address text: the form posts the chosen address id only, and the server looks it up.
export default class extends Controller {
  static targets = ["select", "preview", "submit", "reason"]

  connect() {
    this.choose()
  }

  choose() {
    const id = this.hasSelectTarget ? this.selectTarget.value : ""
    this.previewTargets.forEach((preview) => {
      preview.hidden = preview.dataset.addressId !== id
    })
    const ready = id !== ""
    if (this.hasSubmitTarget) {
      this.submitTarget.disabled = !ready
      // The reason it is disabled only describes the button while it is disabled.
      if (ready) this.submitTarget.removeAttribute("aria-describedby")
      else if (this.hasReasonTarget) this.submitTarget.setAttribute("aria-describedby", this.reasonTarget.id)
    }
    if (this.hasReasonTarget) this.reasonTarget.hidden = ready
  }
}
