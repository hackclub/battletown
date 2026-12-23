import { Controller } from "@hotwired/stimulus"

// Keyboard shortcuts on the staff review pages (after Save Point's): a single key, with no modifier, clicks or focuses the element inside this
// controller that carries data-shortcut="<key>". Links and buttons are clicked; fields are focused. Nothing fires while typing in a field, and no
// key ever approves or rejects: decisions still go through their own button and its confirmation.
export default class extends Controller {
  connect() {
    this.onKey = this.onKey.bind(this)
    document.addEventListener("keydown", this.onKey)
  }

  disconnect() {
    document.removeEventListener("keydown", this.onKey)
  }

  onKey(event) {
    if (event.defaultPrevented || event.repeat || event.metaKey || event.ctrlKey || event.altKey) return
    if (this.typing(event.target)) return

    const target = this.element.querySelector(`[data-shortcut="${CSS.escape(event.key.toLowerCase())}"]`)
    if (!target || target.closest("[hidden]")) return

    event.preventDefault()
    if (target.matches("input, select, textarea")) {
      target.focus()
    } else {
      target.click()
    }
  }

  typing(element) {
    return element instanceof HTMLElement && (element.isContentEditable || element.matches("input, select, textarea"))
  }
}
