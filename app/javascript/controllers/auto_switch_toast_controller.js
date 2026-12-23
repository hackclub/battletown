import { Controller } from "@hotwired/stimulus"

// The one-time "Now on <project>" notice (projects/_auto_switch_toast). The card is plain markup in the page, early in the tab order. This adds
// what only a script can: a dismiss button, and letting the card go after LIFETIME. It never goes while the pointer is over it or a key has focus
// in it (the player is reading or reaching for "Back to ..."), and its clock does not run while a pop-up (a <dialog>) is open: the card is hidden
// then, and comes back, with a fresh clock, when the last pop-up closes. It never takes focus.
const LIFETIME = 15000
const FADE = 180

export default class extends Controller {
  static targets = ["card", "close"]

  connect() {
    this.over = false
    this.closeTarget.hidden = false
    this.cardTarget.classList.add("auto-switch-toast__card--dismissible")
    this.observer = new MutationObserver(() => this.sync())
    this.observer.observe(document.body, { subtree: true, attributes: true, attributeFilter: ["open"] })
    this.element.addEventListener("pointerenter", () => { this.over = true; this.sync() })
    this.element.addEventListener("pointerleave", () => { this.over = false; this.sync() })
    this.element.addEventListener("focusin", () => this.sync())
    this.element.addEventListener("focusout", () => setTimeout(() => this.sync(), 0))
    this.element.addEventListener("keydown", (event) => { if (event.key === "Escape") this.dismiss() })
    this.sync()
  }

  disconnect() {
    this.observer?.disconnect()
    clearTimeout(this.timer)
  }

  // Hidden while a pop-up is open; otherwise visible, with the clock running unless the player is on it.
  sync() {
    if (this.leaving) return

    const popup = document.querySelector("dialog[open]")
    const held = this.over || this.element.contains(document.activeElement)
    this.element.hidden = !!popup
    clearTimeout(this.timer)
    if (popup || held) return

    this.timer = setTimeout(() => this.dismiss(), LIFETIME)
  }

  dismiss() {
    if (this.leaving) return
    this.leaving = true
    clearTimeout(this.timer)
    this.element.classList.add("auto-switch-toast--leaving")
    setTimeout(() => this.remove(), window.matchMedia("(prefers-reduced-motion: reduce)").matches ? 0 : FADE)
  }

  remove() {
    this.observer?.disconnect()
    this.element.remove()
  }
}
