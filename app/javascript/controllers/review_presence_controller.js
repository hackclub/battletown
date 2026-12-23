import { Controller } from "@hotwired/stimulus"

// Keeps a ship claimed for the reviewer while they are really reviewing it: the tab is showing, the window has focus and they have touched the page
// in the last few minutes. While that holds it sends a heartbeat that takes or renews the soft lock (every minute; the lock lapses by itself after 15).
// When it stops holding (hidden tab, lost focus, idle, leaving the page) it lets the lock go so someone else can take the ship. A ship another
// reviewer holds is never taken here (the page offers "Take over" for that).
export default class extends Controller {
  static values = { url: String, releaseUrl: String, idleSeconds: { type: Number, default: 180 }, beatSeconds: { type: Number, default: 60 } }

  connect() {
    this.lastSeen = Date.now()
    this.holding = false
    this.touch = () => { this.lastSeen = Date.now(); if (!this.holding) this.evaluate() }
    this.evaluate = this.evaluate.bind(this)
    this.leave = () => this.stop()
    ;["pointermove", "pointerdown", "keydown", "scroll", "wheel", "touchstart"].forEach((name) => window.addEventListener(name, this.touch, { passive: true }))
    document.addEventListener("visibilitychange", this.evaluate)
    window.addEventListener("focus", this.evaluate)
    window.addEventListener("blur", this.evaluate)
    window.addEventListener("pagehide", this.leave)
    this.tick = setInterval(this.evaluate, 5000)
    this.evaluate()
  }

  disconnect() {
    clearInterval(this.tick)
    ;["pointermove", "pointerdown", "keydown", "scroll", "wheel", "touchstart"].forEach((name) => window.removeEventListener(name, this.touch))
    document.removeEventListener("visibilitychange", this.evaluate)
    window.removeEventListener("focus", this.evaluate)
    window.removeEventListener("blur", this.evaluate)
    window.removeEventListener("pagehide", this.leave)
    this.stop()
  }

  active() {
    return document.visibilityState === "visible" && document.hasFocus() && Date.now() - this.lastSeen < this.idleSecondsValue * 1000
  }

  evaluate() {
    if (this.active()) {
      if (!this.holding || Date.now() - this.lastBeat >= this.beatSecondsValue * 1000) this.beat()
    } else if (this.holding) {
      this.stop()
    }
  }

  async beat() {
    this.holding = true
    this.lastBeat = Date.now()
    try {
      const response = await fetch(this.urlValue, { method: "POST", headers: { Accept: "application/json", "X-CSRF-Token": this.token() }, credentials: "same-origin" })
      if (!response.ok) return
      const body = await response.json()
      // Someone else has it, or it is your own ship: stop sending, nothing was taken.
      if (!body.held) this.holding = false
    } catch (_error) {
      // A dropped connection just means the next beat tries again.
    }
  }

  stop() {
    if (!this.holding) return
    this.holding = false
    fetch(this.releaseUrlValue, { method: "POST", keepalive: true, headers: { Accept: "application/json", "X-CSRF-Token": this.token() }, credentials: "same-origin" })
  }

  token() {
    return document.querySelector("meta[name=csrf-token]")?.content || ""
  }
}
