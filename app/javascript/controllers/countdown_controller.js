import { Controller } from "@hotwired/stimulus"

// Keeps a time-left reading ticking inside a pill on the boost card and pop-ups (streak: the time left today, "2h 53m"; free merch: the time left in the week, "6d 2h").
// The server renders the first reading (see DashboardHelper#boost_clock), so without JavaScript it is simply right as of the page load. It also hands over the END
// instant and the server's own "now" at render time (ISO 8601). The time left is the end instant minus the server's clock as this device sees it: the device's offset
// from the server (server now minus device now) is worked out here, never trusting the device clock itself, so a wrong device clock cannot skew it.
// A page Turbo restores from its cache (the back button) still carries the "now" it was rendered with, which is older than the real offset by the time it sat in the
// cache. The device clock's real offset never changes, and every reading of it can only be too small (by the age of the page, plus a little network time), so the
// offset kept is the LARGEST one seen since the document loaded: a stale snapshot never lowers it and the countdown resumes at the real time left, not the old one.
// While less than `urgentBelow` seconds are left the pill carries `is-urgent`. At zero it stays at 0m.
let serverOffsetMs = null // server clock minus device clock, the largest reading so far

export default class extends Controller {
  static values = { endsAt: String, serverNow: String, urgentBelow: Number }
  static targets = ["time"]

  connect() {
    this.learnOffset()
    this.tick()
    this.timer = setInterval(() => this.tick(), 1000)
  }

  disconnect() {
    clearInterval(this.timer)
  }

  learnOffset() {
    const reading = Date.parse(this.serverNowValue) - Date.now()
    if (Number.isNaN(reading)) return
    if (serverOffsetMs === null || reading > serverOffsetMs) serverOffsetMs = reading
  }

  secondsLeft() {
    const end = Date.parse(this.endsAtValue)
    if (Number.isNaN(end)) return 0
    return Math.max(Math.floor((end - (Date.now() + (serverOffsetMs || 0))) / 1000), 0)
  }

  tick() {
    const seconds = this.secondsLeft()
    const days = Math.floor(seconds / 86400)
    const hours = Math.floor((seconds % 86400) / 3600)
    const minutes = Math.floor((seconds % 3600) / 60)
    const text = days >= 1 ? `${days}d ${hours}h` : seconds >= 3600 ? `${Math.floor(seconds / 3600)}h ${minutes}m` : `${Math.floor(seconds / 60)}m`
    if (this.hasTimeTarget) this.timeTarget.textContent = text
    if (this.urgentBelowValue > 0) this.element.classList.toggle("is-urgent", seconds < this.urgentBelowValue)
  }
}
