import { Controller } from "@hotwired/stimulus"

// One quest on the ship form: its "What did you do for this quest?" box shows only while the quest is ticked, and is required then (the browser
// stops an empty submit; "Save draft" skips the browser's checks, and the server judges a submit). Without JavaScript the box is always on the
// page. The server's "needs an answer" line goes as soon as the player types or unticks.
export default class extends Controller {
  static targets = [ "box", "detail", "text" ]

  connect() { this.sync() }

  sync() {
    const on = this.boxTarget.checked
    this.detailTarget.hidden = !on
    this.textTarget.toggleAttribute("required", on)
    if (!on) this.dropError()
  }

  typed() { this.dropError() }

  dropError() {
    this.detailTarget.querySelectorAll("[role='alert']").forEach((line) => line.closest("div:not(.quest-picker__note)")?.remove())
    this.textTarget.removeAttribute("aria-invalid")
  }
}
