import { Controller } from "@hotwired/stimulus"

// The Lapse split slider: recorded Lapse time as one bar with two handles. Left of the first handle is art (the default for Lapse), between the
// two is coding, right of the second is not working. One component in two places:
// - under each recording (it has a url): moving a handle redraws, letting go saves that recording's split, and the answer (the ship's new totals) goes to
//   the window as lapse-split:totals (for the ship bar) and lapse-split:change (for the hours slider, which works out the cap);
// - the ship's bar (no url): the total of the recordings. It is read-only while recordings are listed (lapse-split:lock), so nothing is edited in two
//   places; with no recordings listed it stays editable and tells the hours slider itself (lapse-split:change), as it always did.
export default class extends Controller {
  static targets = ["art", "counted", "summary", "artLabel", "codingLabel", "hint"]
  static values = { recorded: Number, cut: Number, coding: Number, url: String, key: String, locked: Boolean }

  connect() {
    const counted = this.recordedValue - this.cutValue
    this.artTarget.value = this.round(counted - this.codingValue)
    this.countedTarget.value = this.round(counted)
    this.draw()
    this.applyLock()
  }

  // The ship's bar follows the recordings' totals; it is read-only once recordings are listed.
  lock(event) {
    this.lockedValue = event.detail.locked
    this.applyLock()
  }

  applyLock() {
    this.artTarget.disabled = this.lockedValue
    this.countedTarget.disabled = this.lockedValue
    if (this.hasHintTarget) this.hintTarget.hidden = !this.lockedValue
  }

  totals(event) {
    this.cutValue = Math.min(event.detail.cut, this.recordedValue)
    this.codingValue = Math.min(event.detail.coding, this.recordedValue - this.cutValue)
    this.connect()
  }

  // Letting go of a handle on a recording saves its split in seconds (the server rewrites the ship's totals from all of them).
  async save() {
    if (!this.urlValue) return
    // One save at a time per recording: a save asked for while another is out goes after it, with the latest handles.
    if (this.saving) { this.saveAgain = true; return }
    this.saving = true
    try { await this.send() } finally {
      this.saving = false
      if (this.saveAgain) { this.saveAgain = false; this.save() }
    }
  }

  async send() {
    const counted = this.recordedValue - this.cutValue
    const body = new URLSearchParams({ timelapse_id: this.keyValue, duration_seconds: Math.round(this.recordedValue * 3600), art_seconds: Math.round((counted - this.codingValue) * 3600), coding_seconds: Math.round(this.codingValue * 3600) })
    try {
      const response = await fetch(this.urlValue, { method: "PATCH", headers: { "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content || "", Accept: "application/json" }, body })
      const answer = await response.json()
      if (!response.ok) { this.summaryTarget.textContent = answer.error || "Not saved"; this.summaryTarget.hidden = false; return }
      this.draw()
      const detail = { cut: answer.lapse_cut, coding: answer.lapse_coding }
      window.dispatchEvent(new CustomEvent("lapse-split:totals", { detail }))
      window.dispatchEvent(new CustomEvent("lapse-split:change", { detail }))
    } catch (error) {
      this.summaryTarget.textContent = "Not saved: check your connection"
      this.summaryTarget.hidden = false
    }
  }

  // `event.target` is the handle being moved: the art handle pushes the counted one along and the counted handle stops at the art one.
  change(event) {
    let art = parseFloat(this.artTarget.value) || 0
    let counted = parseFloat(this.countedTarget.value) || 0
    if (event.target === this.artTarget) counted = Math.max(counted, art)
    else art = Math.min(art, counted)
    this.artTarget.value = art
    this.countedTarget.value = counted
    this.cutValue = this.recordedValue - counted
    this.codingValue = counted - art
    this.draw()
    if (!this.urlValue) window.dispatchEvent(new CustomEvent("lapse-split:change", { detail: { cut: this.cutValue, coding: this.codingValue } }))
  }

  draw() {
    const total = this.recordedValue || 1
    const counted = this.recordedValue - this.cutValue
    const art = counted - this.codingValue
    this.element.style.setProperty("--art", art / total)
    this.element.style.setProperty("--counted", counted / total)
    const text = (hours) => this.recordedValue < 1.5 ? `${Math.round(hours * 60)} min` : `${this.round(hours)} h`
    this.label(this.artLabelTarget, text(art), "art")
    this.label(this.codingLabelTarget, text(this.codingValue), "coding")
    this.summaryTarget.textContent = this.cutValue > 0.004 ? `${this.urlValue ? "Not working" : "Not counted"} ${text(this.cutValue)}.` : ""
    this.summaryTarget.hidden = !this.summaryTarget.textContent
    // The two numbers sit under their handles; when the handles are close the second one drops a line so they never overlap.
    const track = this.artTarget.parentElement.clientWidth || 1
    this.codingLabelTarget.classList.toggle("lapse-split__value--low", (counted - art) / total * track < 110)
  }

  // The hours with their name under them, the way the approved-hours slider labels its handles.
  label(node, hours, name) {
    const small = document.createElement("small")
    small.textContent = name
    node.replaceChildren(hours, small)
  }

  round(hours) { return Math.round(hours * 100) / 100 }
}
