import { Controller } from "@hotwired/stimulus"

// Sends its form when a choice inside it changes (the projects page's "Active project" radios). Put it on the form, with
// `data-action="change->change-submit#submit"` on the form too (a change bubbles up from the radio). Arrow keys move a radio group's choice one
// radio at a time, so the send waits a moment after the last change: walking down the list is one save, of where you stopped. The page that
// answers is a new one, so the controller remembers (sessionStorage) that focus was in the group and puts it back on the checked radio.
// Without JavaScript the form's own Save button, shown inside a <noscript>, does the same.
const WAIT = 500 // ms after the last change
const KEY = "change-submit-refocus"

export default class extends Controller {
  connect() {
    if (sessionStorage.getItem(KEY) !== this.element.id) return

    sessionStorage.removeItem(KEY)
    this.element.querySelector("input:checked")?.focus({ preventScroll: true })
  }

  disconnect() { clearTimeout(this.timer) }

  submit() {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.send(), WAIT)
  }

  send() {
    if (this.element.contains(document.activeElement)) sessionStorage.setItem(KEY, this.element.id)
    this.element.requestSubmit()
  }
}
