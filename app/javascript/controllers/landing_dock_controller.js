import { Controller } from "@hotwired/stimulus"

// The landing page's dock (landing/_dock): shown once the hero's button (a watch target) has scrolled out of view, hidden again while it is on screen. While it is
// hidden it is inert, so its button cannot be tabbed to. It is fixed to the bottom of the screen while you scroll, and comes to rest in its slot under the FAQ card
// (target "slot", in the sky above the hills): once the slot's bottom edge is on screen the dock is anchored there and scrolls with the page, so it never covers the hills.
export default class extends Controller {
  static targets = [ "dock", "watch", "slot" ]

  connect() {
    if ("IntersectionObserver" in window) {
      const showing = new Set()
      this.observer = new IntersectionObserver((entries) => {
        entries.forEach((entry) => entry.isIntersecting ? showing.add(entry.target) : showing.delete(entry.target))
        const away = showing.size > 0
        this.dockTarget.classList.toggle("is-away", away)
        this.dockTarget.inert = away
      })
      this.watchTargets.forEach((watch) => this.observer.observe(watch))
    }
    if (this.hasSlotTarget) {
      this.anchor = () => requestAnimationFrame(() => this.place())
      window.addEventListener("scroll", this.anchor, { passive: true })
      window.addEventListener("resize", this.anchor)
      this.place()
    }
  }

  place() {
    const anchored = this.slotTarget.getBoundingClientRect().bottom <= window.innerHeight
    this.dockTarget.classList.toggle("is-anchored", anchored)
  }

  disconnect() {
    if (this.observer) this.observer.disconnect()
    if (this.anchor) {
      window.removeEventListener("scroll", this.anchor)
      window.removeEventListener("resize", this.anchor)
    }
  }
}
