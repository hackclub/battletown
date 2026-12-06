import { Controller } from "@hotwired/stimulus"

// Your own row in the crew pop-up: tapping (or pressing) the row's button shows or hides the Leave button beside it, for touch where there is no hover.
// The CSS shows it on hover and on keyboard focus by itself; this adds the tap.
export default class extends Controller {
  toggle(event) {
    const open = this.element.toggleAttribute("data-open")
    event.currentTarget.setAttribute("aria-expanded", open ? "true" : "false")
  }
}
