import { Controller } from "@hotwired/stimulus"

// The staff review checklist: each check is open (evidence and Yes/No) until answered, then collapses to one line and focus moves to the next
// unanswered check. Answers are kept in the page only. Approve (the button whose id is the `approve` value) stays disabled until every required
// check is Yes; a No fills the reject note (the field whose id is the `note` value) with that check's reason, and Rejecting stays available.
export default class extends Controller {
  static targets = ["item", "status"]
  static values = { approve: String, note: String }

  connect() {
    this.answers = new Map()
    this.render()
  }

  answer(event) {
    const item = event.currentTarget.closest("[data-review-checklist-target='item']")
    this.answers.set(item.dataset.key, event.currentTarget.dataset.answer)
    this.render()
    this.focusNext(item)
  }

  change(event) {
    const item = event.currentTarget.closest("[data-review-checklist-target='item']")
    this.answers.delete(item.dataset.key)
    this.render()
    item.querySelector("[data-answer='yes']")?.focus()
  }

  focusNext(from) {
    const next = this.itemTargets.slice(this.itemTargets.indexOf(from) + 1).find((item) => !this.answers.has(item.dataset.key))
    next?.querySelector("[data-answer='yes']")?.focus()
  }

  render() {
    this.itemTargets.forEach((item) => {
      const answer = this.answers.get(item.dataset.key)
      item.querySelector(".review-check__open").hidden = !!answer
      const done = item.querySelector(".review-check__done")
      done.hidden = !answer
      item.dataset.state = answer || "open"
      if (answer) {
        done.querySelector(".review-check__result").textContent = answer === "yes" ? "Yes" : "No"
      }
    })

    const required = this.itemTargets.filter((item) => item.dataset.required === "true")
    const passed = required.every((item) => this.answers.get(item.dataset.key) === "yes")
    const failed = this.itemTargets.filter((item) => this.answers.get(item.dataset.key) === "no")
    const left = required.filter((item) => !this.answers.has(item.dataset.key)).length

    const approve = document.getElementById(this.approveValue)
    if (approve) approve.disabled = !passed

    const note = document.getElementById(this.noteValue)
    if (note && failed.length) {
      const text = failed.map((item) => item.dataset.fail).join(". ")
      if (!note.dataset.touched || note.dataset.auto === note.value) {
        note.value = text
        note.dataset.auto = text
        note.dataset.touched = "1"
      }
    }

    this.statusTarget.textContent = failed.length
      ? `${failed.length} failed: reject with the note below, or change an answer.`
      : left > 0 ? `${left} required ${left === 1 ? "check" : "checks"} left.` : "All required checks passed: you can approve."
  }
}
