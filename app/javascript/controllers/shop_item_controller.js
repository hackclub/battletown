import { Controller } from "@hotwired/stimulus"

// The Armoury: a card's title link (the real item page) opens that item's pop-up instead of leaving the page.
// The dialog itself runs on the site's modal controller (backdrop click, Escape, the Turbo cache); this one only opens it and gives focus back.
// A click with a modifier key, a middle click, or a browser with no <dialog> follows the link as usual.
export default class extends Controller {
  open(event) {
    const dialog = document.getElementById(event.params.dialog)
    if (!dialog || typeof dialog.showModal !== "function") return
    if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return

    event.preventDefault()
    this.opener = event.currentTarget
    this.byPointer = event.detail > 0 // a click from the mouse or a finger counts at least 1; Enter on a focused link is 0
    if (!this.watchingKeys) {
      this.watchingKeys = true
      document.addEventListener("keydown", () => { this.lastKeyAt = Date.now() }, true) // Escape closes the dialog right after this
    }
    if (!dialog.open) dialog.showModal()
  }

  // Closed by any route: focus goes back to the link that opened it (Safari does not focus a link on click, so the browser's own return can miss).
  // Only a keyboard person gets the focus ring back: after a mouse or touch open, the opener is marked (data-pointer-focus, see application.css)
  // until the next key press or until focus leaves it, because Safari and Chrome treat a script's focus() as keyboard focus.
  returned() {
    const opener = this.opener
    if (!opener) return
    const closedByKey = this.lastKeyAt && Date.now() - this.lastKeyAt < 300
    if (this.byPointer && !closedByKey) {
      opener.dataset.pointerFocus = ""
      const clear = () => {
        delete opener.dataset.pointerFocus
        document.removeEventListener("keydown", clear, true)
        opener.removeEventListener("blur", clear)
      }
      document.addEventListener("keydown", clear, true)
      opener.addEventListener("blur", clear)
    }
    opener.focus({ preventScroll: true, focusVisible: false })
  }
}
