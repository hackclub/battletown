import { Controller } from "@hotwired/stimulus"

// Keeps a time-left reading ticking inside a pill on the boost card and pop-ups (streak: the time left today, "2h 53m"; free merch: the time left in the week, "6d 2h").
// The server renders the first reading (see DashboardHelper#boost_clock), so without JavaScript it is simply right as of the page load. It hands over the seconds
// LEFT, not an end instant, and this counts down from the moment it connects: the player's own clock, right or wrong, never matters. While less than `urgentBelow`
// seconds are left the pill carries `is-urgent`. At zero it stays at 0m.
export default class extends Controller {
  static values = { remaining: Number, urgentBelow: Number }
  static targets = ["time"]

  connect() {
    this.startedAt = performance.now()
    this.tick()
    this.timer = setInterval(() => this.tick(), 1000)
  }

  disconnect() {
    clearInterval(this.timer)
  }

  tick() {
    const seconds = Math.max(this.remainingValue - Math.floor((performance.now() - this.startedAt) / 1000), 0)
    const days = Math.floor(seconds / 86400)
    const hours = Math.floor((seconds % 86400) / 3600)
    const minutes = Math.floor((seconds % 3600) / 60)
    const text = days >= 1 ? `${days}d ${hours}h` : seconds >= 3600 ? `${Math.floor(seconds / 3600)}h ${minutes}m` : `${Math.floor(seconds / 60)}m`
    if (this.hasTimeTarget) this.timeTarget.textContent = text
    if (this.urgentBelowValue > 0) this.element.classList.toggle("is-urgent", seconds < this.urgentBelowValue)
  }
}
