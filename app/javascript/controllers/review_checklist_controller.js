import { Controller } from "@hotwired/stimulus"

// The staff review checklist and its floating bar. Each check is open (evidence and Yes/No) until answered, then collapses to one line and focus
// moves to the next unanswered check. Answers live in the page only.
//
// The bar picks an outcome for you: Approve when every required check is Yes, Reject when a "severe" check (fraud-like) is No, Changes needed for
// any other No. Click another outcome to override (then it stays yours). Changes needed and Reject open a message box filled with one bullet per No,
// until you edit it. Send presses the real form on the page (the approve button, or the reject button after copying the message into its note),
// so hours, quests, confirmations and every server rule still apply. Approve stays disabled until every required check is Yes.
// Changes needed and Reject are the same server action today (the teen can fix and ship again); only the message opening differs.
const OPENINGS = { changes: "Changes needed:", reject: "Rejected:" }
const SEND = { approve: "Approve", changes: "Send changes needed", reject: "Reject" }

export default class extends Controller {
  static targets = ["warning", "saved", "blocker", "final", "item", "status", "panel", "note", "noteLabel", "count", "outcome", "send"]
  static values = { approve: String, reject: String, note: String, max: Number, draftUrl: String, outcomeField: String, draft: Object, draftAt: String, draftBy: String }

  connect() {
    this.answers = new Map()
    this.manual = null
    this.edited_ = false
    // Checks the server could answer itself (data-auto="yes|no") start answered; the reviewer can change them.
    this.autos = new Set()
    this.itemTargets.forEach((item) => {
      if (item.dataset.auto) {
        this.answers.set(item.dataset.key, item.dataset.auto)
        this.autos.add(item.dataset.key)
      }
    })
    this.restoreDraft()
    this.render()
  }

  disconnect() { clearTimeout(this.timer) }

  // The reviewer's unsent work from last time (this page's draft), put back as it was. A draft someone else saved is shown with their name.
  restoreDraft() {
    const draft = this.draftValue || {}
    this.baseAt = this.draftAtValue || ""
    Object.entries(draft.answers || {}).forEach(([key, answer]) => {
      if (!this.itemTargets.some((item) => item.dataset.key === key)) return
      this.answers.set(key, answer)
      this.autos.delete(key)
    })
    if (draft.outcome) this.manual = draft.outcome
    if (typeof draft.note === "string" && draft.note) {
      this.noteTarget.value = draft.note
      this.edited_ = true
    }
    const tech = document.getElementById("ship-technical-features")
    if (tech && draft.technical_features) tech.value = draft.technical_features
    Object.entries(draft.overrides || {}).forEach(([key, reason]) => {
      const input = document.getElementById(`override-${key}`)
      if (input) input.value = reason
    })
    if (this.draftByValue && this.draftAtValue) this.warn(`${this.draftByValue} saved a draft here at ${new Date(this.draftAtValue).toLocaleTimeString()}. You are continuing from it.`)
  }

  warn(text, force = false) {
    this.warningTarget.hidden = !text
    this.warningTarget.textContent = text || ""
    if (text && force) {
      const button = document.createElement("button")
      button.type = "button"
      button.className = "btn btn--sm"
      button.textContent = "Save mine anyway"
      button.addEventListener("click", () => { this.force = true; this.save() })
      this.warningTarget.append(" ", button)
    }
  }

  // Autosave, a moment after the last change. Nothing is decided by it.
  save() {
    this.render()
    clearTimeout(this.timer)
    this.savedTarget.textContent = "Saving..."
    this.timer = setTimeout(() => this.persist(), 600)
  }

  async persist() {
    const overrides = {}
    this.element.querySelectorAll("input[id^='override-']").forEach((input) => { overrides[input.id.replace("override-", "")] = input.value })
    const body = {
      answers: Object.fromEntries(this.answers), outcome: this.manual || "", note: this.edited_ ? this.noteTarget.value : "",
      technical_features: document.getElementById("ship-technical-features")?.value || "", overrides, base: this.baseAt, force: this.force ? "1" : ""
    }
    try {
      const response = await fetch(this.draftUrlValue, {
        method: "PATCH", credentials: "same-origin",
        headers: { "Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": document.querySelector("meta[name='csrf-token']")?.content || "" },
        body: JSON.stringify(body)
      })
      if (response.status === 409) {
        const info = await response.json()
        this.warn(`${info.by} saved a draft here at ${new Date(info.at).toLocaleTimeString()}, after you opened it. Yours is not saved.`, true)
        this.savedTarget.textContent = "Not saved"
        return
      }
      if (!response.ok) throw new Error(response.status)
      const info = await response.json()
      this.baseAt = info.at
      this.force = false
      this.warn("")
      this.savedTarget.textContent = `Draft saved ${new Date(info.at).toLocaleTimeString()}`
    } catch {
      this.savedTarget.textContent = "Could not save the draft"
    }
  }

  answer(event) {
    const item = event.currentTarget.closest("[data-review-checklist-target='item']")
    this.answers.set(item.dataset.key, event.currentTarget.dataset.answer)
    this.autos.delete(item.dataset.key)
    this.save()
    this.focusNext(item)
  }

  change(event) {
    const item = event.currentTarget.closest("[data-review-checklist-target='item']")
    this.answers.delete(item.dataset.key)
    this.autos.delete(item.dataset.key)
    this.save()
    item.querySelector("[data-answer='yes']")?.focus()
  }

  pick(event) {
    this.manual = event.currentTarget.dataset.outcome
    this.save()
  }

  edited() {
    this.edited_ = true
    this.updateCount()
    this.save()
  }

  send() {
    const outcome = this.outcome()
    if (outcome === "approve") {
      const button = document.getElementById(this.approveValue)
      if (button && !button.disabled) button.click()
      return
    }
    if (!this.noteTarget.value.trim()) {
      this.noteTarget.focus()
      return
    }
    document.getElementById(this.noteValue).value = this.noteTarget.value.trim()
    const field = document.getElementById(this.outcomeFieldValue)
    if (field) field.value = outcome
    document.getElementById(this.rejectValue)?.click()
  }

  focusNext(from) {
    const next = this.itemTargets.slice(this.itemTargets.indexOf(from) + 1).find((item) => !this.answers.has(item.dataset.key))
    next?.querySelector("[data-answer='yes']")?.focus()
  }

  failed() { return this.itemTargets.filter((item) => this.answers.get(item.dataset.key) === "no") }

  required() { return this.itemTargets.filter((item) => item.dataset.required === "true") }

  // Every blocker that a reason can lift has one typed (the server checks this too).
  blockersLifted() {
    return this.blockerTargets.every((box) => {
      const input = box.querySelector("input")
      return box.dataset.overridable === "true" && input && input.value.trim() !== ""
    })
  }

  allPassed() { return this.required().every((item) => this.answers.get(item.dataset.key) === "yes") }

  // The outcome the bar is on: the reviewer's pick, else the one the answers point to (Approve until something is answered No).
  outcome() {
    if (this.manual) return this.manual
    const failed = this.failed()
    if (failed.some((item) => item.dataset.severe === "true")) return "reject"
    return failed.length ? "changes" : "approve"
  }

  render() {
    this.itemTargets.forEach((item) => {
      const answer = this.answers.get(item.dataset.key)
      item.querySelector(".review-check__open").hidden = !!answer
      const done = item.querySelector(".review-check__done")
      done.hidden = !answer
      item.dataset.state = answer || "open"
      if (answer) done.querySelector(".review-check__result").textContent = answer === "yes" ? "Yes" : "No"
      done.querySelector(".review-check__auto").hidden = !this.autos.has(item.dataset.key)
    })
    // The Unified YSWS section opens once every required check is Yes.
    if (this.hasFinalTarget) this.finalTarget.hidden = !this.allPassed()

    const failed = this.failed()
    const left = this.required().filter((item) => !this.answers.has(item.dataset.key)).length
    const outcome = this.outcome()
    const approve = document.getElementById(this.approveValue)
    if (approve) approve.disabled = !this.allPassed() || !this.blockersLifted()

    this.outcomeTargets.forEach((button) => {
      const on = button.dataset.outcome === outcome
      button.setAttribute("aria-pressed", on)
      button.classList.toggle("btn--primary", on && button.dataset.outcome === "approve")
      button.classList.toggle("btn--danger", on && button.dataset.outcome !== "approve")
      if (button.dataset.outcome === "approve") button.disabled = !this.allPassed() || !this.blockersLifted()
    })

    const open = outcome !== "approve"
    this.panelTarget.hidden = !open
    if (open) {
      this.noteLabelTarget.textContent = `${outcome === "reject" ? "Reject" : "Changes needed"} (click to change)`
      if (!this.edited_) this.noteTarget.value = this.bullets(outcome, failed)
      this.updateCount()
    }
    this.sendTarget.textContent = SEND[outcome]
    this.sendTarget.disabled = outcome === "approve" && (!this.allPassed() || !this.blockersLifted())

    this.statusTarget.textContent = failed.length
      ? `${failed.length} of ${this.itemTargets.length} failed`
      : left > 0 ? `${left} required ${left === 1 ? "check" : "checks"} left` : "All required checks passed"
  }

  bullets(outcome, failed) {
    if (!failed.length) return `${OPENINGS[outcome]}\n- `
    let text = `${OPENINGS[outcome]}\n${failed.map((item) => `- ${item.dataset.fail}`).join("\n")}`
    while (text.length > this.maxValue && text.includes("\n- ")) text = text.slice(0, text.lastIndexOf("\n- "))
    return text.slice(0, this.maxValue)
  }

  updateCount() {
    this.countTarget.textContent = `${this.noteTarget.value.length} of ${this.maxValue} characters.`
  }
}
