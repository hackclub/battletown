import { Controller } from "@hotwired/stimulus"

// The gear menu on the dashboard and the Armoury (layouts/_account_menu): a <details> that already opens and closes without JavaScript. This adds
//   - aria-expanded on the button, kept in step with the open state,
//   - Enter or Space on the button opens it and puts focus on the first item (a mouse click leaves focus where it is);
//     ArrowDown does the same, ArrowUp lands on the last item,
//   - Escape closes it, and puts focus back on the button if focus was inside the menu,
//   - a click outside, or focus leaving the menu (Tab past Sign out, Shift+Tab back off the button), closes it,
//   - choosing an item closes it,
//   - ArrowDown / ArrowUp / Home / End move between the items.
// Tab alone walks through the items in order, so the menu works without ever touching an arrow key.
export default class extends Controller {
  static targets = ["button", "items"]

  connect() { this.sync() }

  sync() {
    const open = this.element.open
    this.buttonTarget.setAttribute("aria-expanded", open ? "true" : "false")
    // The keyboard opened it (see keydown): move into the menu now it is showing. Never for a mouse or touch open.
    if (open && this.focusOnOpen) this.focusItem(this.focusOnOpen)
    this.focusOnOpen = null
  }

  close({ refocus = false } = {}) {
    if (!this.element.open) return
    this.element.open = false
    this.sync()
    if (refocus) this.buttonTarget.focus()
  }

  escape(event) {
    if (event.key !== "Escape" || !this.element.open) return
    event.preventDefault()
    // Only pull focus back when it is in the menu: if it has already moved on to the page, leave it there.
    this.close({ refocus: this.element.contains(document.activeElement) })
  }

  clickOutside(event) {
    if (this.element.contains(event.target)) return
    this.focusOnOpen = null
    this.close()
  }

  // A link or the Sign out button was chosen: close the menu (the page changes, or the form is sent, as it does anyway).
  clickInside(event) {
    if (event.target.closest("a, button")) this.close({ refocus: event.target.closest("a") !== null })
  }

  // Focus left the menu for somewhere else (Tab past the last item, Shift+Tab off the button). relatedTarget is where it went; it is
  // empty when it went to nothing focusable, so look again once the move has settled. A click on the page is clickOutside's job.
  focusout(event) {
    // A press on the panel (an item, or the gap around one) is not the person leaving. Safari does not focus a link or an empty spot on
    // mousedown, so focus goes to <main> and the menu would close under the pointer before the click: Admin and Settings did nothing there.
    if (this.pressing) return
    if (event.relatedTarget) {
      if (!this.element.contains(event.relatedTarget)) this.close()
      return
    }
    setTimeout(() => {
      const active = document.activeElement
      if (this.element.open && active !== document.body && !this.element.contains(active)) this.close()
    }, 0)
  }

  keydown(event) {
    const items = this.menuItems
    if (event.target === this.buttonTarget) {
      // Opening from the keyboard: remember where focus should land once the <details> has opened (sync does the move). The
      // browser itself does the opening for Enter and Space, so a mouse and a keyboard open go the same way.
      if (event.key === "Enter" || event.key === " ") this.focusOnOpen = "first"
      if (event.key === "ArrowDown" || event.key === "ArrowUp") {
        event.preventDefault()
        this.focusOnOpen = event.key === "ArrowDown" ? "first" : "last"
        if (this.element.open) this.sync()
        else {
          this.element.open = true
          this.sync()
        }
      }
      return
    }
    if (!this.element.open) return

    const index = items.indexOf(document.activeElement)
    const moves = { ArrowDown: index + 1, ArrowUp: index - 1, Home: 0, End: items.length - 1 }
    if (!(event.key in moves)) return
    event.preventDefault()
    items[(moves[event.key] + items.length) % items.length]?.focus()
  }

  // A pointer press on the button is not a keyboard open, even if a key was pressed a moment before.
  pointerdown() {
    this.focusOnOpen = null
    this.pressing = true
    const release = () => {
      document.removeEventListener("pointerup", release, true)
      document.removeEventListener("pointercancel", release, true)
      setTimeout(() => { this.pressing = false }, 0)
    }
    document.addEventListener("pointerup", release, true)
    document.addEventListener("pointercancel", release, true)
  }

  focusItem(which) {
    const items = this.menuItems
    ;(which === "last" ? items[items.length - 1] : items[0])?.focus()
  }

  get menuItems() { return Array.from(this.itemsTarget.querySelectorAll("[role=menuitem], [role=menuitemradio]")) }
}
