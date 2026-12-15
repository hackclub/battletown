import { Controller } from "@hotwired/stimulus"

// A short silent recording in the docs. It plays while at least a quarter of it is on screen and stops when it leaves, so a
// page of recordings never plays them all at once. The button pauses it for good (and starts it again). With "reduce motion"
// set it never starts by itself: the still picture shows, and the button shows the play triangle. Without JavaScript the still shows.
export default class extends Controller {
  static targets = ["video", "toggle"]

  connect() {
    this.reduced = window.matchMedia("(prefers-reduced-motion: reduce)").matches
    this.stopped = this.reduced
    this.onScreen = false
    this.toggleTarget.hidden = false
    this.label()
    if (!("IntersectionObserver" in window)) return
    this.observer = new IntersectionObserver(([entry]) => {
      this.onScreen = entry.isIntersecting
      this.sync()
    }, { threshold: 0.25 })
    this.observer.observe(this.videoTarget)
  }

  disconnect() {
    this.observer?.disconnect()
    this.videoTarget.pause()
  }

  toggle() {
    this.stopped = !this.stopped
    this.label()
    this.sync()
  }

  sync() {
    if (this.onScreen && !this.stopped) this.videoTarget.play().catch(() => {})
    else this.videoTarget.pause()
  }

  label() {
    this.toggleTarget.dataset.state = this.stopped ? "paused" : "playing"
    this.toggleTarget.setAttribute("aria-label", this.stopped ? "Play the recording" : "Pause the recording")
  }
}
