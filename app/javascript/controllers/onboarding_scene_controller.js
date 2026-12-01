import { Controller } from "@hotwired/stimulus"

// The scene behind the onboarding steps is data-turbo-permanent, so Turbo keeps it across steps. Its one moving part that depends on the step is the
// coin, which sits at `--ob-progress` (0 to 1, from the server's own step numbers) along the ground; CSS transitions it. On a full page load the coin
// starts at the left and rolls to its place, so the first step has a little motion too.
// Turbo moves a kept element when it swaps the page, which disconnects and reconnects this controller: the coin's place is already on the element
// then (an inline custom property), so only the very first connect starts it from the left.
export default class extends Controller {
  connect() {
    if (this.element.style.getPropertyValue("--ob-progress")) return
    this.element.style.setProperty("--ob-progress", "0")
    requestAnimationFrame(() => requestAnimationFrame(() => this.element.style.setProperty("--ob-progress", this.element.dataset.progress)))
  }

  // Turbo is about to swap in the next step: remember where its coin goes.
  prepare(event) {
    this.next = event.detail.newBody.querySelector("#onboarding-scene")?.dataset.progress
  }

  update() {
    const next = this.next
    this.next = null
    if (next != null) this.element.style.setProperty("--ob-progress", next)
  }
}
