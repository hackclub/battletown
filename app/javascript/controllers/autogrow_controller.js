import { Controller } from "@hotwired/stimulus"

// Every textarea inside grows to fit its text (CSS field-sizing does it where supported; this is the fallback) up to the stylesheet's max height.
export default class extends Controller {
  connect() {
    this.fit = (event) => { if (event.target.tagName === "TEXTAREA") this.size(event.target) }
    this.element.addEventListener("input", this.fit)
    this.element.addEventListener("click", this.refresh = () => setTimeout(() => this.all(), 0))
    this.all()
  }

  disconnect() {
    this.element.removeEventListener("input", this.fit)
    this.element.removeEventListener("click", this.refresh)
  }

  all() { this.element.querySelectorAll("textarea").forEach((area) => this.size(area)) }

  size(area) {
    if (CSS.supports("field-sizing", "content") || !area.offsetParent) return
    area.style.height = "auto"
    area.style.height = `${area.scrollHeight}px`
  }
}
