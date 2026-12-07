import { Controller } from "@hotwired/stimulus"

// Two or more tabs over panels on one page: buttons (data-name) show the panel with the same data-name; the others are hidden. Which one opens
// first is the `active` value. Nothing is stored or sent: reloading opens the first again.
export default class extends Controller {
  static targets = ["tab", "panel"]
  static values = { active: String }

  connect() {
    const wanted = window.location.hash.slice(1)
    if (this.tabTargets.some((tab) => tab.dataset.name === wanted)) this.activeValue = wanted
    this.render()
  }

  show(event) {
    this.activeValue = event.currentTarget.dataset.name
  }

  activeValueChanged() { if (this.hasTabTarget) this.render() }

  render() {
    this.tabTargets.forEach((tab) => {
      const on = tab.dataset.name === this.activeValue
      tab.setAttribute("aria-selected", on)
      tab.tabIndex = on ? 0 : -1
      tab.classList.toggle("btn--primary", on)
    })
    this.panelTargets.forEach((panel) => { panel.hidden = panel.dataset.name !== this.activeValue })
  }
}
