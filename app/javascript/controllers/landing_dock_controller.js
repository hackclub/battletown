import { Controller } from "@hotwired/stimulus"

// The landing page's dock (landing/_dock): shown once the hero's button has scrolled out of view, hidden again while it, or the footer
// (both marked as watch targets), is on screen. While it is hidden it is inert, so its button cannot be tabbed to.
export default class extends Controller {
  static targets = [ "dock", "watch" ]

  connect() {
    if (!("IntersectionObserver" in window)) return

    const showing = new Set()
    this.observer = new IntersectionObserver((entries) => {
      entries.forEach((entry) => entry.isIntersecting ? showing.add(entry.target) : showing.delete(entry.target))
      const away = showing.size > 0
      this.dockTarget.classList.toggle("is-away", away)
      this.dockTarget.inert = away
    })
    this.watchTargets.forEach((watch) => this.observer.observe(watch))
  }

  disconnect() {
    if (this.observer) this.observer.disconnect()
  }
}
