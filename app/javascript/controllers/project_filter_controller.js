import { Controller } from "@hotwired/stimulus"

// The filter field and fold of the dashboard's long Hackatime project list (projects/_hackatime_picker, inline). It only hides and shows rows, so
// every box stays in the form and a ticked row still submits while it is filtered out. The field and "Show fewer" appear once this runs; without
// JavaScript the list just scrolls. The filter searches every row, folded ones too: while it has text the fold is open, and it goes back to how
// it was when the field is cleared.
export default class extends Controller {
  static targets = ["filter", "option", "empty", "more", "less"]

  connect() {
    if (this.hasFilterTarget) this.filterTarget.hidden = false
    if (this.hasLessTarget) this.lessTarget.hidden = false
  }

  filter() {
    const query = this.filterTarget.value.trim().toLowerCase()
    if (this.hasMoreTarget) {
      if (query && this.wasOpen === undefined) this.wasOpen = this.moreTarget.open
      if (query) this.moreTarget.open = true
      else if (this.wasOpen !== undefined) { this.moreTarget.open = this.wasOpen; this.wasOpen = undefined }
    }
    let shown = 0
    this.optionTargets.forEach((row) => {
      const match = row.dataset.name.includes(query)
      row.hidden = !match
      if (match) shown += 1
    })
    if (this.hasEmptyTarget) this.emptyTarget.hidden = shown > 0
  }

  // "Show fewer" at the bottom of the open list: fold it, clear any filter, and bring the top of the list back into view.
  fewer() {
    this.moreTarget.open = false
    this.wasOpen = undefined
    if (this.hasFilterTarget && this.filterTarget.value) { this.filterTarget.value = ""; this.filter() }
    this.element.scrollIntoView({ block: "nearest" })
  }

  // Enter in the filter must not submit the "Link it" form.
  ignoreEnter(event) {
    event.preventDefault()
  }
}
