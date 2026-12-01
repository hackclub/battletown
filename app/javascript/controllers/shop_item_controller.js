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
    if (!dialog.open) dialog.showModal()
  }

  // Closed by any route: focus goes back to the link that opened it (Safari does not focus a link on click, so the browser's own return can miss).
  returned() {
    this.opener?.focus({ preventScroll: true })
  }
}
