import { Controller } from "@hotwired/stimulus"

// Hides the floating review panels, leaving the bottom bar; the choice is remembered per reviewer.
export default class extends Controller {
  static targets = ["button"]
  static values = { key: String }

  connect() { this.set(this.read()) }

  toggle() {
    const collapsed = !this.element.classList.contains("review-bar--collapsed")
    this.set(collapsed)
    try { localStorage.setItem(this.keyValue, collapsed ? "1" : "0") } catch (_) {}
  }

  read() {
    try { return localStorage.getItem(this.keyValue) === "1" } catch (_) { return false }
  }

  set(collapsed) {
    this.element.classList.toggle("review-bar--collapsed", collapsed)
    this.buttonTarget.setAttribute("aria-expanded", String(!collapsed))
    this.buttonTarget.setAttribute("aria-label", collapsed ? "Show the review panel" : "Hide the review panel")
  }
}
