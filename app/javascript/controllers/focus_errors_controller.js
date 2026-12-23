import { Controller } from "@hotwired/stimulus"

// A page that came back with a form error (a plain re-render, no new page): move focus to the error summary and scroll it into view,
// so a keyboard or screen reader user, or someone on a phone looking at the top of a long page, knows the save failed. The element
// needs tabindex="-1". Does nothing when there is no error inside.
//
// Turbo scrolls a re-rendered page back to the top after it has inserted it, which is after this controller connects: so the scroll is
// repeated once the render has finished (turbo:render), and once more on the next frame for a page that was not rendered by Turbo.
export default class extends Controller {
  connect() {
    if (!this.element.querySelector("[role='alert']")) return
    this.reveal()
    this.afterRender = () => this.reveal()
    document.addEventListener("turbo:render", this.afterRender, { once: true })
    this.frame = requestAnimationFrame(() => this.reveal())
  }

  disconnect() {
    if (this.afterRender) document.removeEventListener("turbo:render", this.afterRender)
    if (this.frame) cancelAnimationFrame(this.frame)
  }

  reveal() {
    if (!this.element.isConnected) return
    this.element.focus({ preventScroll: true })
    this.element.scrollIntoView({ block: "center" })
  }
}
