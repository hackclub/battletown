import { Controller } from "@hotwired/stimulus"

// The review page's tabs are Basecoat tabs (class "tabs": basecoat.js sets aria-selected, the roving tabindex, hides the other panel and moves
// between tabs with the arrow keys, Home and End). The sliding pill is CSS (admin.css: it reads which tab is aria-selected). What is left here is
// the one thing Basecoat does not do: an address with a #name (/admin/ships/6#review) opens the tab with that data-name.
export default class extends Controller {
  connect() {
    const wanted = window.location.hash.slice(1)
    const tab = wanted && this.element.querySelector(`[role="tab"][data-name="${CSS.escape(wanted)}"]`)
    if (!tab || tab.getAttribute("aria-selected") === "true") return
    if (this.element.dataset.tabsInitialized) tab.click()
    else this.element.addEventListener("basecoat:initialized", () => tab.click(), { once: true })
  }
}
