import { Controller } from "@hotwired/stimulus"

// The page's content security policy refuses style="" attributes, so the graph's numbers travel as data attributes and are set here (the CSSOM is allowed).
export default class extends Controller {
  static targets = ["bar"]
  static values = { days: Number }

  connect() {
    this.element.style.setProperty("--days", this.daysValue)
    this.barTargets.forEach((bar) => bar.style.setProperty("--share", bar.dataset.share))
  }
}
