import { Controller } from "@hotwired/stimulus"

// The browser knows its own time zone, so nobody is asked for it. Two jobs, both optional:
//  - A `field` target (the onboarding schedule step's hidden input): on connect, put the browser's IANA zone name in it, so it is sent with the
//    form. The server maps it to the zone it stores, checks it against its list, and falls back to a safe default if it is missing or unknown.
//  - A `url` value (the layout's hidden span): tell the server the zone when it may have changed. Only rendered while the player has not chosen a
//    zone by hand; the server checks that again. Sent once per tab session for each zone.
export default class extends Controller {
  static targets = ["field"]
  static values = { url: String }

  connect() {
    const zone = Intl.DateTimeFormat().resolvedOptions().timeZone
    if (!zone) return
    if (this.hasFieldTarget) this.fieldTarget.value = zone
    if (this.hasUrlValue) this.send(zone)
  }

  send(zone) {
    if (sessionStorage.getItem("time-zone-sent") === zone) return

    fetch(this.urlValue, {
      method: "PATCH",
      headers: { "Content-Type": "application/json", "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.content },
      body: JSON.stringify({ time_zone: zone })
    }).then((response) => { if (response.ok) sessionStorage.setItem("time-zone-sent", zone) }).catch(() => {})
  }
}
