import { Controller } from "@hotwired/stimulus"

// The reviewer's to-dos on the dashboard: each tick saves as it is made (no button). Without JS the form's own button sends them.
export default class extends Controller {
  async save() {
    try {
      await fetch(this.element.action, { method: "POST", body: new FormData(this.element), headers: { "Accept": "text/plain", "X-Requested-With": "XMLHttpRequest" }, credentials: "same-origin" })
    } catch {
      // The tick stays on screen; the next one tries again.
    }
  }
}
