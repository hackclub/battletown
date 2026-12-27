import { Controller } from "@hotwired/stimulus"

// Tells the server the browser's own time zone when it may have changed. Only rendered while the player has not chosen a zone by hand; the
// server checks that again. Sent once per tab session for each zone.
export default class extends Controller {
  static values = { url: String }

  connect() {
    const zone = Intl.DateTimeFormat().resolvedOptions().timeZone
    if (!zone || sessionStorage.getItem("time-zone-sent") === zone) return

    fetch(this.urlValue, {
      method: "PATCH",
      headers: { "Content-Type": "application/json", "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.content },
      body: JSON.stringify({ time_zone: zone })
    }).then((response) => { if (response.ok) sessionStorage.setItem("time-zone-sent", zone) }).catch(() => {})
  }
}
