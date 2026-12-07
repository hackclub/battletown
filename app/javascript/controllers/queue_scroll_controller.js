import { Controller } from "@hotwired/stimulus"

// The queue strip scrolls sideways when there are more cards than fit: the ship on screen starts centred, the arrows page through, and an arrow only
// shows when there is more to see in that direction.
export default class extends Controller {
  static targets = ["strip"]

  connect() {
    const current = this.stripTarget.querySelector("[aria-current]")
    if (current) this.stripTarget.scrollLeft = current.closest("li").offsetLeft - (this.stripTarget.clientWidth - current.offsetWidth) / 2
    this.update()
  }

  back() { this.page(-1) }
  next() { this.page(1) }

  page(direction) {
    const smooth = !window.matchMedia("(prefers-reduced-motion: reduce)").matches
    this.stripTarget.scrollBy({ left: direction * this.stripTarget.clientWidth * 0.8, behavior: smooth ? "smooth" : "auto" })
  }

  update() {
    const strip = this.stripTarget
    const scroller = strip.parentElement
    const room = strip.scrollWidth - strip.clientWidth > 2
    scroller.querySelector(".review-queue__arrow--back").hidden = !room || strip.scrollLeft < 2
    scroller.querySelector(".review-queue__arrow--next").hidden = !room || strip.scrollLeft > strip.scrollWidth - strip.clientWidth - 2
    scroller.dataset.fade = room ? "on" : "off"
  }
}
