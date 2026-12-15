import { Controller } from "@hotwired/stimulus"

// The projects overview after "Make active": the page that answers is a new one, so keyboard focus would fall to the page. A switch form leaving the page
// (a PATCH to .../activate) is remembered (sessionStorage), and when the new page connects, focus goes to the project that is now active: the element marked
// data-overview-focus (its name in version a, its row's summary in version c). Version b hands focus back to its radio itself (change_submit_controller.js).
const KEY = "overview-focus-active"

export default class extends Controller {
  connect() {
    if (sessionStorage.getItem(KEY) !== "1") return

    sessionStorage.removeItem(KEY)
    this.frame = requestAnimationFrame(() => this.element.querySelector("[data-overview-focus]")?.focus({ preventScroll: true }))
  }

  disconnect() { if (this.frame) cancelAnimationFrame(this.frame) }

  mark(event) {
    const form = event.target
    if (form instanceof HTMLFormElement && /\/activate$/.test(new URL(form.action, location.href).pathname)) sessionStorage.setItem(KEY, "1")
  }
}
