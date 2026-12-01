import { Controller } from "@hotwired/stimulus"

// The dashboard's first step while Hackatime has seen nothing yet: asks the page again every 45 seconds (only while the tab is showing),
// so the "Which one is yours?" list appears by itself once a project shows up. "Check now" does it at once. It stops when the step
// goes away (the page it reloads no longer has this controller).
export default class extends Controller {
  static targets = [ "status" ]

  connect() {
    this.timer = setInterval(() => { if (document.visibilityState === "visible") this.reload() }, 45000)
  }

  disconnect() {
    clearInterval(this.timer)
  }

  check(event) {
    event.preventDefault()
    this.reload()
  }

  reload() {
    if (this.hasStatusTarget) this.statusTarget.textContent = "Checking Hackatime…"
    window.Turbo.visit(window.location.href, { action: "replace" })
  }
}
