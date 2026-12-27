import { Controller } from "@hotwired/stimulus"

// The daily goal slider in the v2 calendar panel (dashboard/v2/_goal_slider) saves by itself: a moment after the slider stops moving (its `change` fires on release, and on each
// arrow key) the form is sent, so there is no Save button. The wait keeps a run of arrow presses, or a drag back and forth, to one save. The save is the onboarding pace step's own
// (PATCH /onboarding/schedule) and answers with a redirect back to the dashboard, so the page comes back with the new goal; the panel was open, so a flag in sessionStorage
// tells calendar_panel_controller.js to open it again on the new page.
export const REOPEN_KEY = "calendar-panel-reopen"
const WAIT = 600 // ms after the last change

export default class extends Controller {
  disconnect() { this.cancel() }

  // The range input changed (pace-slider has already put the stop's minutes in the hidden field: the field's own change handler runs first, on the input).
  queue() {
    this.cancel()
    this.timer = setTimeout(() => this.save(), WAIT)
  }

  cancel() {
    clearTimeout(this.timer)
    this.timer = null
  }

  save() {
    this.timer = null
    try { sessionStorage.setItem(REOPEN_KEY, "1") } catch { /* storage off: the panel just stays closed after the save */ }
    this.element.requestSubmit()
  }
}
