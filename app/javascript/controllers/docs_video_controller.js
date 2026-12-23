import { Controller } from "@hotwired/stimulus"

// A short silent recording in the docs, shown like a GIF: it plays by itself, over and over, with no controls on it. It plays
// while at least a quarter of it is on screen and stops when it leaves, so a page of recordings never plays them all at once.
// Clicking it (or Enter/Space on it) pauses it, and a pause mark shows on it until it is clicked again. With "reduce motion"
// set it never starts by itself: the still picture shows with the pause mark. Without JavaScript the still shows.
//
// The video tag loops by itself. Safari loops (and plays again after a pause) only when the server answers byte-range
// requests: production does, and config/initializers/dev_asset_byte_ranges.rb makes development do the same. Should a
// browser still reach the end, the recording is wound back and played again here.
export default class extends Controller {
  static targets = ["video", "toggle"]

  connect() {
    this.reduced = window.matchMedia("(prefers-reduced-motion: reduce)").matches
    this.stopped = this.reduced
    this.onScreen = false
    this.toggleTarget.hidden = false
    this.label()
    this.again = () => this.restart()
    this.videoTarget.addEventListener("ended", this.again)
    if (!("IntersectionObserver" in window)) return
    this.observer = new IntersectionObserver(([entry]) => {
      this.onScreen = entry.isIntersecting
      this.sync()
    }, { threshold: 0.25 })
    this.observer.observe(this.videoTarget)
  }

  disconnect() {
    this.observer?.disconnect()
    this.videoTarget.removeEventListener("ended", this.again)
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

  restart() {
    this.videoTarget.currentTime = 0
    this.sync()
  }

  label() {
    this.toggleTarget.dataset.state = this.stopped ? "paused" : "playing"
    this.toggleTarget.setAttribute("aria-label", this.stopped ? "Play the recording" : "Pause the recording")
  }
}
