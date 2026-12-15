import { Controller } from "@hotwired/stimulus"

// Sends its form the moment a choice inside it changes (the projects page's "Active project" radios). Put it on the form, with
// `data-action="change->change-submit#submit"` on the form too (a change bubbles up from the radio). Without JavaScript the form's own
// Save button, shown inside a <noscript>, does the same.
export default class extends Controller {
  submit() {
    this.element.requestSubmit()
  }
}
