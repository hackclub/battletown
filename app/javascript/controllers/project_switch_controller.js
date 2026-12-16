import { Controller } from "@hotwired/stimulus"

// The projects menu on the dashboard band's project name (dashboard/project_entries/_menu). It sits next to the account-menu controller
// (which does the opening, closing and keys) and only answers two questions: which way does the panel open, and how tall may it be? The menu hangs UP from
// the band, and the band is not always at the bottom of the window (the page scrolls), so each time the menu opens (or the window changes) the room above
// the button is measured. If it is less than the panel needs for its heading, one project row and the two pinned rows, and the room below is larger, the
// panel opens DOWN instead (data-direction="down", top set from the button's own box). Either way the panel is held to the room it has, and only its
// project list scrolls (project_entry.css). Read-only: it changes a data attribute and CSS custom properties on the menu.
const MARGIN = 12 // px left between the panel and the edge of the window
const GAP = 8 // px between the panel and the button (--space-2)

export default class extends Controller {
  static targets = ["button", "panel", "list"]

  connect() { this.fit = this.fit.bind(this) }

  fit() {
    if (!this.element.open) return
    const button = this.buttonTarget.getBoundingClientRect()
    const [top, bottom] = this.bounds()
    const above = button.top - top - GAP - MARGIN
    const below = bottom - button.bottom - GAP - MARGIN
    const row = this.listTarget.querySelector(".project-switch__item")
    const need = this.panelTarget.offsetHeight - this.listTarget.offsetHeight + (row ? row.offsetHeight : 0)
    const down = above < need && below > above
    const room = Math.max(down ? below : above, 0)
    this.element.dataset.direction = down ? "down" : "up"
    this.panelTarget.style.setProperty("--panel-room", `${room}px`)
    if (down) this.panelTarget.style.setProperty("--panel-top", `${button.bottom - this.element.getBoundingClientRect().top + GAP}px`)
    this.peek(row)
  }

  // A list that scrolls must look like one: when the projects do not all fit, the list is cut through the middle of a row (never between two rows),
  // so the next project shows at its edge and the player knows there are more. The cut is measured, never a guess: it is the tallest whole-rows-plus-half
  // that still fits the room the panel was given.
  peek(row) {
    const list = this.listTarget
    list.style.removeProperty("--list-room")
    if (!row || list.scrollHeight <= list.clientHeight) return
    const half = row.offsetHeight / 2
    const pitch = row.offsetHeight + parseFloat(getComputedStyle(list).rowGap || 0)
    const whole = Math.max(1, Math.floor((list.clientHeight - half) / pitch))
    list.style.setProperty("--list-room", `${whole * pitch + half}px`)
  }

  // The edges the panel may not cross: the window's, and the stage's when the stage clips what hangs out of it (the redesigned band does).
  bounds() {
    let top = 0
    let bottom = window.innerHeight
    const stage = this.element.closest(".stage")
    if (stage && getComputedStyle(stage).overflowY !== "visible") {
      const box = stage.getBoundingClientRect()
      top = Math.max(top, box.top)
      bottom = Math.min(bottom, box.bottom)
    }
    return [top, bottom]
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
