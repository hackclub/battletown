import { Controller } from "@hotwired/stimulus"

// Rails flash messages as toasts. The layout renders each one as a Basecoat toast (theme/toast.css): <div class="toast" data-category data-duration>.
// basecoat.js does the rest of the lifecycle: it starts the timer from data-duration (5 s notice and info, 9 s alert and warning, 15 s when the
// message carries a button), and toast.close() plays the leave animation and removes the element. With no JavaScript the toasts stay on the page as
// cards at the top, so a message is never lost. With it the list is moved to the end of the body (the Tab order of the old toasts). What this adds: `data-ready` on the list (the script is running: the toasts animate in and the
// dashboard's top offset applies), the dismiss cross (hidden in the markup until now) and the "toasts:dismiss" window event (a pop-up opening over the
// page asks for the toasts to go, see modal_controller). Nothing clears the list before Turbo caches a page: a toast still on screen when you leave is in
// the cached copy and shows again on Back, as the Notyf toasts did (kept on purpose, see changes/menus.md).
//
// The toasts are not inside Basecoat's #toaster on purpose: its script makes every toast but the newest inert, pauses timers on hover and adds swipe
// (see theme/toast.css), none of which the site's toasts did.
export default class extends Controller {
  static targets = ["dismiss"]

  connect() {
    // The list goes to the end of the page, as the old toasts' container was: a button in a toast is the last stop of the Tab order, not the first
    // (the markup is early in the layout so that, with no script, the cards are at the top of the reading order). Moving it reconnects this controller once.
    if (document.body.lastElementChild !== this.element) {
      document.body.append(this.element)
      return
    }
    this.element.dataset.ready = ""
    this.dismissTargets.forEach((button) => { button.hidden = false })
  }

  dismiss(event) { this.close(event.currentTarget.closest(".toast")) }

  dismissAll() { this.element.querySelectorAll(".toast").forEach((toast) => this.close(toast)) }

  // basecoat.js puts close() on a toast when it starts it; a toast it has not reached yet is simply removed.
  close(toast) {
    if (!toast) return
    if (typeof toast.close === "function") toast.close()
    else toast.remove()
  }
}
