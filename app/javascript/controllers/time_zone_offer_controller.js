import { Controller } from "@hotwired/stimulus"

// Offers to switch a time zone chosen by hand when the browser reports another one. The server decides whether the zones differ (it maps the
// browser's name to the app's); a "Keep" is remembered in this browser for that browser zone.
export default class extends Controller {
  static values = { url: String, switchUrl: String }

  connect() {
    const zone = Intl.DateTimeFormat().resolvedOptions().timeZone
    if (!zone || localStorage.getItem(this.declinedKey(zone))) return

    fetch(`${this.urlValue}?time_zone=${encodeURIComponent(zone)}`, { headers: { Accept: "application/json" } })
      .then((response) => (response.status === 200 ? response.json() : null))
      .then((offer) => { if (offer) this.show(zone, offer) })
      .catch(() => {})
  }

  disconnect() {
    this.card?.remove()
  }

  declinedKey(zone) {
    return `time-zone-declined:${zone}`
  }

  show(zone, offer) {
    const text = document.createElement("section")
    text.textContent = `Your browser says ${offer.zone}. Switch your time zone from ${offer.current}?`
    text.append(this.button("Switch", "primary", () => this.switch(zone)), this.button("Keep", "cream", () => this.keep(zone)))

    const content = document.createElement("div")
    content.className = "toast-content"
    content.setAttribute("role", "status")
    content.append(text)

    const card = document.createElement("div")
    card.className = "toast"
    card.dataset.category = "info"
    card.dataset.toastStatic = ""
    card.dataset.duration = "-1"
    card.append(content)

    const toasts = document.createElement("div")
    toasts.className = "toasts"
    toasts.append(card)
    document.body.append(toasts)
    this.card = toasts
  }

  button(label, variant, action) {
    const button = document.createElement("button")
    button.type = "button"
    button.className = "btn"
    button.dataset.variant = variant
    button.dataset.size = "sm"
    button.textContent = label
    button.addEventListener("click", action)
    return button
  }

  keep(zone) {
    localStorage.setItem(this.declinedKey(zone), "1")
    this.card.remove()
  }

  switch(zone) {
    fetch(this.switchUrlValue, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.content },
      body: JSON.stringify({ time_zone: zone })
    }).then((response) => { if (response.ok) this.card.remove() }).catch(() => {})
  }
}
