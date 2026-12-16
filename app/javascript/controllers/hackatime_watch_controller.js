import { Controller } from "@hotwired/stimulus"

// The dashboard's first step while Hackatime has seen nothing yet: asks the server again every 45 seconds (only while the tab is showing).
// When the step has changed (a project showed up, or Hackatime got connected) it swaps just the next-step section for the fresh one, in place:
// no page reload, so scroll, open pop-ups and the live boss stay as they are. The swapped-in section carries a new copy of this controller
// only while the step is still waiting, so polling stops once the step is done.
export default class extends Controller {
  connect() {
    this.timer = setInterval(() => { if (document.visibilityState === "visible") this.refresh() }, 45000)
  }

  disconnect() {
    clearInterval(this.timer)
  }

  async refresh() {
    if (this.busy) return
    this.busy = true
    try {
      const section = this.element.closest(".stage__next")
      if (section && section.querySelector(".project-switch[open]")) return // the projects menu is open: leave it be, the next tick swaps once it is closed
      const response = await fetch(window.location.href, { headers: { Accept: "text/html", "X-Background-Request": "1" }, credentials: "same-origin" })
      if (!response.ok || response.redirected || !section || !section.isConnected) return
      const fresh = new DOMParser().parseFromString(await response.text(), "text/html").querySelector(".stage__next")
      if (fresh && fresh.dataset.step !== section.dataset.step) section.replaceWith(document.importNode(fresh, true))
    } catch (_error) {
      // Offline or the server is busy: try again at the next tick.
    } finally {
      this.busy = false
    }
  }
}
