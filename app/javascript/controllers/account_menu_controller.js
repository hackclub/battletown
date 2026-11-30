import { Controller } from "@hotwired/stimulus"

// The header's account menu (layouts/_account_menu): a <details> that already opens and closes without JavaScript. This adds
//   - aria-expanded on the button, kept in step with the open state,
//   - Escape closes it and puts focus back on the button,
//   - a click outside, or Tab leaving the menu, closes it,
//   - choosing an item closes it,
//   - ArrowDown / ArrowUp / Home / End move between the items (ArrowDown on the button opens it and lands on the first item).
// Tab alone walks through the items in order, so the menu works without ever touching an arrow key.
export default class extends Controller {
  static targets = ["button", "items"]

  connect() { this.sync() }

  sync() { this.buttonTarget.setAttribute("aria-expanded", this.element.open ? "true" : "false") }

  close({ refocus = false } = {}) {
    if (!this.element.open) return
    this.element.open = false
    this.sync()
    if (refocus) this.buttonTarget.focus()
  }

  escape(event) {
    if (event.key !== "Escape" || !this.element.open) return
    event.preventDefault()
    this.close({ refocus: true })
  }

  clickOutside(event) {
    if (!this.element.contains(event.target)) this.close()
  }

  // A link or the Sign out button was chosen: close the menu (the page changes, or the form is sent, as it does anyway).
  clickInside(event) {
    if (event.target.closest("a, button")) this.close({ refocus: event.target.closest("a") !== null })
  }

  focusout(event) {
    if (event.relatedTarget && !this.element.contains(event.relatedTarget)) this.close()
  }

  keydown(event) {
    const items = this.menuItems
    if (event.target === this.buttonTarget && event.key === "ArrowDown") {
      event.preventDefault()
      this.element.open = true
      this.sync()
      items[0]?.focus()
      return
    }
    if (!this.element.open || event.target === this.buttonTarget) return

    const index = items.indexOf(document.activeElement)
    const moves = { ArrowDown: index + 1, ArrowUp: index - 1, Home: 0, End: items.length - 1 }
    if (!(event.key in moves)) return
    event.preventDefault()
    items[(moves[event.key] + items.length) % items.length]?.focus()
  }

  get menuItems() { return Array.from(this.itemsTarget.querySelectorAll("[role=menuitem]")) }
}
