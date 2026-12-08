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

  // The pill under the active tab. Tabs are equal-width grid columns, so the pill needs only a count and an index (plain numbers, no pixel
  // measuring): it stays correct at any zoom level or window size.
  slide() {
    const index = this.tabTargets.findIndex((candidate) => candidate.dataset.name === this.activeValue)
    const list = this.tabTargets[0]?.parentElement
    if (!list || index < 0) return
    list.style.setProperty("--tab-n", this.tabTargets.length)
    list.style.setProperty("--tab-i", index)
    // The first placement is instant (the pill never grows from nothing); only later moves slide.
    if (!list.classList.contains("review-tabs--ready")) {
      void list.offsetWidth
      list.classList.add("review-tabs--ready")
    }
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
    })
    this.slide()
    this.panelTargets.forEach((panel) => { panel.hidden = panel.dataset.name !== this.activeValue })
  }
}
