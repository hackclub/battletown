import { Controller } from "@hotwired/stimulus"

// Re-checks the page every few seconds by asking Turbo for a fresh copy of it. Used where the page waits on something that
// happens elsewhere (a first Hackatime project showing up). It leaves the page alone while the person is typing in it, and
// stops as soon as the page is left.
export default class extends Controller {
  static values = { seconds: { type: Number, default: 5 } }

  connect() {
    this.timer = window.setInterval(() => this.check(), this.secondsValue * 1000)
  }

  disconnect() {
    window.clearInterval(this.timer)
  }

  check() {
    if (document.hidden) return
    const typing = this.element.querySelector("input:focus, textarea:focus, select:focus")
    const typed = Array.from(this.element.querySelectorAll("input[type=text]")).some((field) => field.value !== field.defaultValue)
    if (typing || typed) return

    window.Turbo.visit(window.location.href, { action: "replace" })
  }
}
