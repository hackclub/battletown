import { Controller } from "@hotwired/stimulus"

// Puts away the element it is on (a notice with a close button).
export default class extends Controller {
  close() { this.element.remove() }
}
