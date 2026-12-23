import { Controller } from "@hotwired/stimulus"

// The "Quests" pop-up of the dashboard (dashboard/_quests): a native <dialog> that shows today's quest rows on narrow windows and phones.
// showModal() gives the inert page behind, trapped focus, Escape and focus back to the button for free; a click on the backdrop closes it too
// (not a drag that began inside the sheet). The dialog is closed before Turbo caches the page so Back never shows a stale open sheet.
export default class extends Controller {
  static targets = [ "dialog" ]

  connect() {
    this.pressedOnBackdrop = false
    this.onPointerDown = (event) => { this.pressedOnBackdrop = event.target === this.dialogTarget }
    this.dialogTarget.addEventListener("pointerdown", this.onPointerDown)
    this.beforeCache = () => this.dialogTarget.open && this.dialogTarget.close()
    document.addEventListener("turbo:before-cache", this.beforeCache)
  }

  disconnect() {
    this.dialogTarget.removeEventListener("pointerdown", this.onPointerDown)
    document.removeEventListener("turbo:before-cache", this.beforeCache)
  }

  open() {
    if (!this.dialogTarget.open) this.dialogTarget.showModal()
  }

  close() {
    this.dialogTarget.close()
  }

  backdrop(event) {
    if (event.target === this.dialogTarget && this.pressedOnBackdrop) this.close()
    this.pressedOnBackdrop = false
  }
}
