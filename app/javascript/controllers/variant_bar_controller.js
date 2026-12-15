import { Controller } from "@hotwired/stimulus"

// The staff version picker (projects/_variant_bar): closes on Escape (focus goes back to its tab) and on a click anywhere outside it.
export default class extends Controller {
  static targets = ["tab"]

  escape(event) {
    if (event.key !== "Escape" || !this.element.open) return

    this.element.open = false
    this.tabTarget.focus()
  }

  outside(event) {
    if (this.element.open && !this.element.contains(event.target)) this.element.open = false
  }
}
