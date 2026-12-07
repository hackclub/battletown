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

  // The pill under the active tab: its left and width go to the tab list as CSS variables, and the stylesheet animates the move.
  slide() {
    const tab = this.tabTargets.find((candidate) => candidate.dataset.name === this.activeValue)
    const list = tab?.parentElement
    if (!list) return
    list.style.setProperty("--pill-x", `${tab.offsetLeft}px`)
    list.style.setProperty("--pill-w", `${tab.offsetWidth}px`)
    // The first placement is instant (the pill never grows from nothing); only later moves slide, keeping the target tab's full size throughout.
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
