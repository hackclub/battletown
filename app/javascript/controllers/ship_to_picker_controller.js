import { Controller } from "@hotwired/stimulus"

// The address step's dropdown. Shows the preview of the chosen address and enables the submit button only once an address is
// chosen (and shows why it is disabled until then). The server may start the dropdown on an address (the primary one): that counts as chosen. It never reads or sends address text: the form posts the chosen address id only, and the server looks it up.
export default class extends Controller {
  static targets = ["select", "preview", "submit", "reason"]

  connect() {
    this.choose()
  }

  // The dropdown is loaded into a lazy frame after this controller connects, and "Check again" replaces it: each time the select
  // comes or goes the button and the reason line are put back in step with it (no select: disabled, with the reason shown).
  selectTargetConnected() {
    this.choose()
  }

  selectTargetDisconnected() {
    this.choose()
  }

  // The previews arrive with the select; if they are added after it, the one for a selected address is shown then.
  previewTargetConnected() {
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
      // The reason it is disabled only describes the button while it is disabled. Only that one id is added or taken away: the page may keep
      // others there (the availability notice, the shortage line of the option picker).
      if (this.hasReasonTarget) this.describe(this.submitTarget, this.reasonTarget.id, !ready)
    }
    // With no submit target (a locked page: the button stays disabled whatever is chosen) the reason keeps standing.
    if (this.hasReasonTarget) this.reasonTarget.hidden = ready && this.hasSubmitTarget
  }

  describe(element, id, on) {
    const ids = (element.getAttribute("aria-describedby") || "").split(/\s+/).filter((token) => token && token !== id)
    if (on) ids.push(id)
    if (ids.length) element.setAttribute("aria-describedby", ids.join(" "))
    else element.removeAttribute("aria-describedby")
  }
}
