import { Controller } from "@hotwired/stimulus"

// Reports how long the dashboard took to show, once per view: milliseconds only, to POST /dashboard/timing. Everything happens after the
// page has loaded, so it adds nothing to what the player waits for.
//
// kind "load": a full page load of the dashboard (the browser's navigation timing: first byte, DOM ready, load event).
// kind "turbo": an in-site link to the dashboard, timed from the click.
// "complete" is when the fonts and every image that is not lazy have arrived too. Nothing is sent for a view whose tab was hidden on the
// way: a browser slows everything down there, and it is not a wait anyone saw.
let clickedAt = null
let loadReported = false
let hidden = document.visibilityState === "hidden"

document.addEventListener("turbo:click", () => { clickedAt = performance.now() })
document.addEventListener("turbo:submit-start", () => { clickedAt = null })
document.addEventListener("turbo:load", () => { setTimeout(() => { clickedAt = null }, 0) }) // after the controller has read it
document.addEventListener("visibilitychange", () => { if (document.visibilityState === "hidden") hidden = true })

export default class extends Controller {
  static values = { url: String }

  connect() {
    // Turbo shows a cached copy first: that is not the page arriving.
    if (document.documentElement.hasAttribute("data-turbo-preview")) return

    const startedAt = clickedAt
    if (startedAt !== null) {
      clickedAt = null
      hidden = document.visibilityState === "hidden"
      this.report("turbo", startedAt)
      return
    }

    const entry = performance.getEntriesByType("navigation")[0]
    if (loadReported || !entry || new URL(entry.name).pathname !== window.location.pathname) return
    loadReported = true
    this.report("load", 0)
  }

  async report(kind, startedAt) {
    if (document.readyState !== "complete") await new Promise((done) => window.addEventListener("load", done, { once: true }))
    await Promise.all([ document.fonts?.ready, ...this.pendingImages() ])
    const complete = performance.now() - startedAt
    await new Promise((done) => setTimeout(done, 0)) // loadEventEnd is filled in once the load handlers have run
    if (!this.element.isConnected || hidden) return // they moved on before the page was complete, or never watched it load

    const body = { kind, complete: Math.round(complete) }
    if (kind === "load") {
      const entry = performance.getEntriesByType("navigation")[0]
      Object.assign(body, { ttfb: Math.round(entry.responseStart), dom: Math.round(entry.domContentLoadedEventEnd), load: Math.round(entry.loadEventEnd) })
    }
    fetch(this.urlValue, {
      method: "POST", keepalive: true, credentials: "same-origin",
      headers: { "Content-Type": "application/json", "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content || "" },
      body: JSON.stringify(body)
    }).catch(() => {})
  }

  pendingImages() {
    return Array.from(document.images)
      .filter((image) => !image.complete && image.loading !== "lazy")
      .map((image) => new Promise((done) => {
        image.addEventListener("load", done, { once: true })
        image.addEventListener("error", done, { once: true })
      }))
  }
}
