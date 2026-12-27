import { Controller } from "@hotwired/stimulus"

// A live "12 / 22" under a text field (the quest title and description on the admin forms). The limit is the one the server checks (Quest, from config
// quests.title_max_chars and description_max_chars); the field's own maxlength stops typing at it. The count turns into a warning at the limit.
export default class extends Controller {
  static targets = [ "input", "out" ]
  static values = { max: Number }

  connect() { this.update() }

  update() {
    const length = this.inputTarget.value.trim().length
    this.outTarget.textContent = `${length} / ${this.maxValue}`
    this.outTarget.classList.toggle("char-count--full", length >= this.maxValue)
  }
}
