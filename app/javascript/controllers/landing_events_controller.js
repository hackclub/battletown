import { Controller } from "@hotwired/stimulus"

// Two anonymous landing-page events. A press on a button marked data-landing-cta reports landing_cta_clicked, and the first time a section
// marked data-landing-section is about half in view it reports landing_scrolled_to (once per section per page load). The names are
// enums on the server; no URL, text or person is ever sent. fetch with keepalive, so a click never waits and navigation is not delayed.
// The observer only calls back when a threshold is crossed, so a section much taller than the screen (the prizes on a phone is about 2,000 px)
// needs small steps: half the screen is a small share of it.
const THRESHOLDS = Array.from({ length: 41 }, (_, i) => i / 40)

export default class extends Controller {
  static values = { url: String }

  connect() {
    this.seen = new Set()
    this.onClick = (event) => {
      const button = event.target.closest("[data-landing-cta]")
      if (button && this.element.contains(button)) this.send({ event: "landing_cta_clicked", cta: button.dataset.landingCta })
    }
    this.element.addEventListener("click", this.onClick)

    if (!("IntersectionObserver" in window)) return
    this.observer = new IntersectionObserver((entries) => entries.forEach((entry) => this.sawSection(entry)), { threshold: THRESHOLDS })
    this.element.querySelectorAll("[data-landing-section]").forEach((el) => this.observer.observe(el))
  }

  disconnect() {
    this.element.removeEventListener("click", this.onClick)
    if (this.observer) this.observer.disconnect()
  }

  // About half of the section, or, for one taller than the screen, half of the screen, is in view.
  sawSection(entry) {
    const name = entry.target.dataset.landingSection
    if (!entry.isIntersecting || this.seen.has(name)) return
    if (entry.intersectionRatio < 0.5 && entry.intersectionRect.height < window.innerHeight * 0.5) return

    this.seen.add(name)
    this.observer.unobserve(entry.target)
    this.send({ event: "landing_scrolled_to", section: name })
  }

  send(body) {
    fetch(this.urlValue, {
      method: "POST", keepalive: true, credentials: "same-origin",
      headers: { "Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content || "" },
      body: JSON.stringify(body)
    }).catch(() => {})
  }
}
