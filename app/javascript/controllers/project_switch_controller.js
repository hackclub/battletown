import { Controller } from "@hotwired/stimulus"

// The projects menu on the dashboard band's project name (entry version b, dashboard/project_entries/_b). It sits next to the account-menu controller
// (which does the opening, closing and keys) and only answers one question: how tall may the panel be? The menu hangs UP from the band, and the band is not always
// at the bottom of the window (the page scrolls), so the room above the button is measured each time the menu opens or the window changes, and the panel
// scrolls inside that room instead of running off the top of the window. Read-only: it changes one CSS custom property on the panel.
const MARGIN = 12 // px left between the panel and the top of the window
const GAP = 8 // px between the panel and the button (--space-2)

export default class extends Controller {
  static targets = ["button", "panel"]

  connect() { this.fit = this.fit.bind(this) }

  fit() {
    if (!this.element.open) return
    const room = this.buttonTarget.getBoundingClientRect().top - GAP - MARGIN
    this.panelTarget.style.setProperty("--panel-room", `${Math.max(room, 0)}px`)
  }

  toggled() {
    if (this.element.open) {
      this.fit()
      window.addEventListener("resize", this.fit)
    } else {
      window.removeEventListener("resize", this.fit)
    }
  }

  disconnect() { window.removeEventListener("resize", this.fit) }
}
