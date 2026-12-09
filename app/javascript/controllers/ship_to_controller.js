import { Controller } from "@hotwired/stimulus"

// The Armoury's "Ship to": picking an address in the dropdown submits the form straight away, so the grid shows what can be sent there.
// The "Show items" button is for when scripts do not run; with them it is hidden. Only the address id is posted.
export default class extends Controller {
  static targets = ["form", "button"]

  connect() {
    if (this.hasButtonTarget) this.buttonTarget.hidden = true
  }

  submit() {
    this.formTarget.requestSubmit()
  }
}
