import { Controller } from "@hotwired/stimulus"

// A searchable multi-select dropdown made of a native <details> and a list of checkboxes. The search box narrows the list,
// the summary says what is ticked, Escape (only the dropdown, never a dialog around it) or a click outside closes it. Without JavaScript the list stays open and every
// checkbox works as a normal form field; the search box only appears once this runs.
//
// With data-multi-select-disabled-value="true" the same dropdown is shown switched off (Hackatime cannot offer a list: see
// projects/_hackatime_picker): it never opens, with a click or the keyboard, and only the box and the summary are on the page.
export default class extends Controller {
  static targets = ["box", "summary", "filter", "option", "empty", "status", "reason"]
  static values = { disabled: Boolean }

  connect() {
    if (this.disabledValue) return this.lock()
    this.filterTarget.hidden = false
    this.boxTarget.open = this.boxTarget.hasAttribute("data-multi-select-open") // the edit pages ask for the list to start open
    this.count()
    this.outside = (event) => { if (!this.element.contains(event.target) && !this.boxTarget.hasAttribute("data-multi-select-open")) this.boxTarget.open = false } // a list that starts open stays open
    this.escape = (event) => {
      if (event.key === "Escape" && this.boxTarget.open) {
        // Only the dropdown closes: inside the Add a project dialog, Escape must not also close the dialog and throw the form away.
        // The next Escape (the dropdown now closed) reaches the dialog as usual.
        event.preventDefault()
        event.stopPropagation()
        this.boxTarget.open = false
        this.summaryTarget.focus()
      }
    }
    document.addEventListener("click", this.outside)
    this.element.addEventListener("keydown", this.escape)
    this.summaryTarget.addEventListener("click", () => { this.userOpened = true })
    this.boxTarget.addEventListener("toggle", () => { if (this.boxTarget.open && this.userOpened) this.filterTarget.focus(); this.userOpened = false }) // only a person opening it takes focus, not a list that starts open
  }

  disconnect() {
    if (this.disabledValue) return
    document.removeEventListener("click", this.outside)
    this.element.removeEventListener("keydown", this.escape)
  }

  // A <summary> opens its <details> on click, and Enter and Space on it arrive as a click: stopping the click keeps it shut for everyone.
  lock() {
    this.boxTarget.open = false
    this.summaryTarget.addEventListener("click", (event) => event.preventDefault())
    this.boxTarget.addEventListener("toggle", () => { this.boxTarget.open = false })
    this.summaryTarget.addEventListener("click", () => this.nudge())
  }

  // Pressing the switched-off box is not a dead end: the reason under it lights up and its button takes focus.
  nudge() {
    if (!this.hasReasonTarget) return
    this.reasonTarget.classList.add("multi__reason--nudge")
    clearTimeout(this.nudgeTimer)
    this.nudgeTimer = setTimeout(() => this.reasonTarget.classList.remove("multi__reason--nudge"), 1500)
    this.reasonTarget.querySelector("a")?.focus()
  }

  // A link that leaves or reloads the form it sits in ("Try again"): the name typed so far goes along so it is not lost.
  carryName(event) {
    const name = this.element.closest("form")?.querySelector("input[name='project[name]']")?.value.trim()
    if (!name) return
    const url = new URL(event.currentTarget.href, window.location.href)
    url.searchParams.set("project[name]", name)
    event.currentTarget.href = url.pathname + url.search + url.hash
  }

  // "Try again" also says it is working, because the reload can take a few seconds when Hackatime is slow.
  retry(event) {
    this.carryName(event)
    event.currentTarget.textContent = "Checking..."
    event.currentTarget.setAttribute("aria-disabled", "true")
  }

  filter() {
    const query = this.filterTarget.value.trim().toLowerCase()
    let shown = 0
    this.optionTargets.forEach((option) => {
      const match = option.dataset.name.includes(query)
      option.hidden = !match
      if (match) shown += 1
    })
    this.emptyTarget.hidden = shown > 0
  }

  // Enter in the search box must not submit the form.
  ignoreEnter(event) {
    event.preventDefault()
  }

  count() {
    const names = this.optionTargets.map((option) => option.querySelector("input")).filter((box) => box.checked).map((box) => box.dataset.label)
    this.summaryTarget.textContent = names.length === 0 ? "Choose projects" : names.length <= 2 ? names.join(", ") : `${names.length} projects chosen`
    this.statusTarget.textContent = names.length === 0 ? (this.statusTarget.dataset.multiSelectEmptyHint || "Choose the Hackatime projects you code this in so your time counts.") : `${names.length} chosen: ${names.join(", ")}`
  }
}
