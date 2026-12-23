import { Controller } from "@hotwired/stimulus"

// Every textarea inside grows to fit its text (CSS field-sizing does it where supported; this is the fallback) up to the stylesheet's max height.
// Script that sets a textarea's text, or shows a hidden one, sends autogrow:refresh to have them measured again.
export default class extends Controller {
  connect() {
    this.fit = (event) => { if (event.target.tagName === "TEXTAREA") this.size(event.target) }
    this.element.addEventListener("input", this.fit)
    this.element.addEventListener("autogrow:refresh", this.all_ = () => this.all())
    this.element.addEventListener("click", this.refresh = () => setTimeout(() => this.all(), 0))
    this.all()
  }

  disconnect() {
    this.element.removeEventListener("input", this.fit)
    this.element.removeEventListener("autogrow:refresh", this.all_)
    this.element.removeEventListener("click", this.refresh)
  }

  all() { this.element.querySelectorAll("textarea").forEach((area) => this.size(area)) }

  size(area) {
    if (CSS.supports("field-sizing", "content") || !area.offsetParent) return
    area.style.height = "auto"
    area.style.height = `${area.scrollHeight + area.offsetHeight - area.clientHeight}px` // scrollHeight leaves out the border
  }
}
