import { Controller } from "@hotwired/stimulus"

// The GIF pool of one variant on the admin message form: add or remove a row, show a small picture of each address, and fill the pool from one of Save Point's
// pools (the library in config/dm_gifs.yml, handed over as JSON). Nothing is saved until the form is.
export default class extends Controller {
  static targets = ["list", "template", "pool"]
  static values = { pools: Object }

  add() {
    this.#append({})
  }

  remove(event) {
    event.currentTarget.closest("[data-message-gifs-target='gif']").remove()
    this.#announce()
  }

  fill() {
    const pool = this.poolsValue[this.poolTarget.value]
    if (!pool) return
    this.listTarget.innerHTML = ""
    pool.forEach((gif) => this.#append(gif))
    this.poolTarget.value = ""
  }

  thumb(event) {
    const row = event.currentTarget.closest("[data-message-gifs-target='gif']")
    this.#picture(row, event.currentTarget.value.trim())
  }

  #append(gif) {
    const number = `${Date.now()}${this.listTarget.children.length}${Math.floor(Math.random() * 1000)}`
    this.listTarget.insertAdjacentHTML("beforeend", this.templateTarget.innerHTML.replaceAll("NEW_GIF", number))
    const row = this.listTarget.lastElementChild
    row.querySelector("input[name$='[url]']").value = gif.url || ""
    row.querySelector("input[name$='[alt]']").value = gif.alt || ""
    this.#picture(row, gif.url || "")
    this.#announce()
  }

  #picture(row, url) {
    const old = row.querySelector(".dm-thumb")
    if (!url.startsWith("https://")) {
      const blank = document.createElement("span")
      blank.className = "dm-thumb dm-thumb--empty"
      old.replaceWith(blank)
      return
    }
    const img = document.createElement("img")
    img.className = "dm-thumb"
    img.alt = ""
    img.loading = "lazy"
    img.referrerPolicy = "no-referrer"
    img.src = url
    old.replaceWith(img)
  }

  // The form's own input listener does not hear a row added or removed, so tell it the form changed (the preview refreshes).
  #announce() {
    this.element.closest("form")?.dispatchEvent(new Event("change", { bubbles: true }))
  }
}
