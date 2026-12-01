import { Controller } from "@hotwired/stimulus"

// The filter field of the dashboard's long Hackatime project list (projects/_hackatime_picker, inline). It only hides and shows rows, so every box
// stays in the form and a ticked row still submits while it is filtered out. The field appears once this runs; without JavaScript the list just scrolls.
export default class extends Controller {
  static targets = ["filter", "option", "empty"]

  connect() {
    if (this.hasFilterTarget) this.filterTarget.hidden = false
  }

  filter() {
    const query = this.filterTarget.value.trim().toLowerCase()
    let shown = 0
    this.optionTargets.forEach((row) => {
      if (!row.closest(".multi__more")) return
      const match = row.dataset.name.includes(query)
      row.hidden = !match
      if (match) shown += 1
    })
    if (this.hasEmptyTarget) this.emptyTarget.hidden = shown > 0
  }

  // Enter in the filter must not submit the "Link it" form.
  ignoreEnter(event) {
    event.preventDefault()
  }
}
