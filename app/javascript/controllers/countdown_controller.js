import { Controller } from "@hotwired/stimulus"

// Keeps a "time left" reading ticking on the boost pop-ups (streak: the time left today, "07:02:06", or "07:02" on the compact card; free merch: the time left in the week, "4d 7h").
// The server renders the first reading (see DashboardHelper#boost_countdown), so without JavaScript it is simply right as of the page load. The end is
// an instant in milliseconds, so the player's own clock zone never matters. At zero it stays at 00:00:00.
export default class extends Controller {
  static values = { end: Number, short: Boolean }

  connect() {
    this.tick()
    this.timer = setInterval(() => this.tick(), 1000)
  }

  disconnect() {
    clearInterval(this.timer)
  }

  tick() {
    const seconds = Math.max(Math.floor((this.endValue - Date.now()) / 1000), 0)
    this.element.textContent = seconds >= 86400
      ? `${Math.floor(seconds / 86400)}d ${Math.floor((seconds % 86400) / 3600)}h`
      : [Math.floor(seconds / 3600), Math.floor((seconds % 3600) / 60), seconds % 60].slice(0, this.shortValue ? 2 : 3).map((part) => String(part).padStart(2, "0")).join(":")
  }
}
