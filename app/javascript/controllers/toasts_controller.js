import { Controller } from "@hotwired/stimulus"
import { Notyf } from "notyf"

// Rails flash messages as toasts (Notyf 3.10.0). The layout renders each flash as <div class="flash flash--TYPE" role="status|alert">
// inside this controller's element: with no JavaScript they stay on the page as cards at the top (toasts.css), and once this runs
// each one is shown as a toast and the original is kept for screen readers only. role="alert" (an assertive announcement) is only on
// alerts; notices are role="status" (polite). The toast itself is hidden from screen readers so nothing is read twice, except a toast
// that carries a button (the "Make it active" one), which stays reachable. Notyf's own announcer is dropped for the same reason.
//
// Turbo swaps the whole <body> on a visit, so the Notyf container is rebuilt whenever the old one has left the page; connect() runs
// again for each new body. An original that was already shown (data-toasted) is never shown twice, so a page coming back from
// Turbo's cache does not repeat its message.
const TYPES = [
  { type: "notice", className: "toast toast--notice", icon: false, duration: 5000 },
  { type: "alert", className: "toast toast--alert", icon: false, duration: 9000 },
  { type: "warning", className: "toast toast--warning", icon: false, duration: 9000 },
  { type: "info", className: "toast toast--info", icon: false, duration: 5000 }
]
const ACTION_DURATION = 15000

let notyf = null

function toaster() {
  if (notyf && notyf.view.container.isConnected) return notyf
  notyf = new Notyf({
    types: TYPES,
    ripple: false,
    dismissible: true,
    position: { x: "center", y: "top" }
  })
  notyf.view.a11yContainer?.remove()
  return notyf
}

// A modal form opening over the page asks for the toasts to go (see modal_controller).
window.addEventListener("toasts:dismiss", () => notyf?.dismissAll())

export default class extends Controller {
  static targets = ["message"]

  messageTargetConnected(element) {
    if (element.dataset.toasted) return
    element.dataset.toasted = "true"

    const type = TYPES.some((t) => t.type === element.dataset.toastType) ? element.dataset.toastType : "info"
    const action = element.querySelector("form")
    const instance = toaster()
    // Pass `duration` only for a toast with a button: an explicit `duration: undefined` overrides the type's own (5 s notice, 9 s alert)
    // in Notyf's option merge and the toast would never go away.
    const options = { type, message: element.innerHTML }
    if (action) options.duration = ACTION_DURATION
    const notification = instance.open(options)
    // Notyf does not hand back the card it built, so find it in its view's list.
    const card = instance.view.notifications.find((entry) => entry.notification === notification)?.node

    const dismiss = card?.querySelector(".notyf__dismiss-btn")
    if (action) {
      action.remove() // the toast's copy of the button is the one in use; the screen-reader original keeps only the sentence
      dismiss?.setAttribute("aria-label", "Dismiss message")
    } else {
      card?.setAttribute("aria-hidden", "true") // read once, from the original; a hidden toast has nothing to tab to
      dismiss?.setAttribute("tabindex", "-1")
    }
    element.classList.add("visually-hidden")
  }
}
