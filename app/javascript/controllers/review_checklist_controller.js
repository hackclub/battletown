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
// The picker says WHICH outcome; the one button beside it says what pressing it does, in other words, so no word appears twice.
const SEND = { approve: "Confirm approval", changes: "Send to teen: changes needed", reject: "Send to teen: rejected" }

export default class extends Controller {
  static targets = ["menu", "timeline", "warning", "saved", "blocker", "final", "item", "status", "panel", "note", "count", "outcome", "send"]
  static values = { activityUrl: String, approve: String, reject: String, note: String, max: Number, draftUrl: String, outcomeField: String, draft: Object, carry: Object, draftAt: String, draftBy: String }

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
    this.applyCarry()
    this.render()
    this.loadActivity()
  }

  // The checks the server can answer by itself (is the repo public, is it original) and the commit timeline, read after the page is up so a slow GitHub
  // never holds it. An answer already given (by the reviewer, or from the saved draft) is never replaced; a computed one can be changed.
  async loadActivity() {
    if (!this.activityUrlValue) return
    try {
      const response = await fetch(this.activityUrlValue, { headers: { Accept: "application/json" }, credentials: "same-origin" })
      if (!response.ok) throw new Error(response.status)
      this.applyActivity(await response.json())
    } catch {
      this.evidence("public_repo", "Could not reach GitHub: answer this one yourself.")
      this.evidence("timeline", "Could not load the commit timeline.")
      this.evidence("original", "Could not run the automatic checks: answer this one yourself.")
    }
  }

  applyActivity(data) {
    const repoText = { public: "Public (checked on GitHub).", private: "GitHub says this repository is private or does not exist.", unknown: "GitHub did not answer: check it yourself." }
    if (typeof data.readme === "number") this.inputs = { readme: data.readme }
    const carry = this.carryValue || {}
    if (typeof data.readme === "number" && carry.readme === data.readme) this.carry("readme", "")
    this.evidence("public_repo", repoText[data.repo] || repoText.unknown)
    if (data.repo === "public") this.auto("public_repo", "yes")
    if (data.repo === "private") this.auto("public_repo", "no")

    const original = data.originality || {}
    const lines = [...(original.flags || []), ...(original.notes || [])]
    this.evidence("original", original.status === "flagged" ? `Flagged automatically: ${lines.join("; ")}.` : `Nothing found against it.${lines.length ? ` (${lines.join("; ")}.)` : ""}`)
    if (original.status === "flagged") this.auto("original", "no")
    if (original.status === "clear") this.auto("original", "yes")

    this.drawTimeline(data)
    this.render()
  }

  // Answers from the project's earlier ship whose input has not changed start answered, collapsed and tagged "from ship N"; the reviewer can change them.
  // Nothing the reviewer already answered is replaced. They are not part of the saved draft (like the computed ones).
  applyCarry() {
    this.carried = new Map()
    const carry = this.carryValue || {}
    Object.entries(carry.answers || {}).forEach(([key, note]) => this.carry(key, note))
  }

  carry(key, note) {
    const carry = this.carryValue || {}
    if (this.answers.has(key) || !this.itemTargets.some((item) => item.dataset.key === key)) return
    this.answers.set(key, "yes")
    this.carried.set(key, `from ship ${carry.from}${note ? `, ${note}` : ""}`)
  }

  evidence(key, text) {
    const node = this.element.querySelector(`[data-evidence="${key}"]`)
    if (node) node.textContent = text
  }

  auto(key, answer) {
    if (this.answers.has(key)) return
    this.answers.set(key, answer)
    this.autos.add(key)
  }

  // Commit markers on a time axis over the ship's window, with the coded time (heartbeat spans, when Hackatime could give them) as shaded blocks and
  // the time between commits in each marker's tooltip. All text goes in as text: commit messages come from GitHub.
  drawTimeline(data) {
    if (!this.hasTimelineTarget) return
    const box = this.timelineTarget
    box.replaceChildren()
    const commits = data.commits || []
    if (data.repo !== "public") { this.evidence("timeline", "No commit history to show."); return }
    this.evidence("timeline", commits.length
      ? `${commits.length} commit${commits.length === 1 ? "" : "s"} in this window${data.spans ? "; shaded blocks are coded time" : "; coded time by commit is not available for this player"}.`
      : "No commits in this window.")
    const W = 720, H = 90, span = Math.max(data.to - data.from, 1)
    const x = (t) => Math.min(Math.max(((t - data.from) / span) * W, 0), W)
    const NS = "http://www.w3.org/2000/svg"
    const el = (name, attrs, text) => {
      const node = document.createElementNS(NS, name)
      Object.entries(attrs).forEach(([key, value]) => node.setAttribute(key, value))
      if (text) node.textContent = text
      return node
    }
    const svg = el("svg", { viewBox: `0 0 ${W} ${H}`, width: "100%", role: "img", "aria-label": "Commit timeline" })
    svg.appendChild(el("line", { x1: 0, y1: 60, x2: W, y2: 60, stroke: "currentColor", "stroke-opacity": 0.4 }))
    ;(data.spans || []).forEach(([a, b]) => svg.appendChild(el("rect", { x: x(a), y: 40, width: Math.max(x(b) - x(a), 1), height: 20, fill: "currentColor", "fill-opacity": 0.2 })))
    const days = Math.max(Math.round(span / 86400), 1)
    for (let i = 0; i <= days; i++) {
      const at = data.from + i * 86400
      svg.appendChild(el("line", { x1: x(at), y1: 60, x2: x(at), y2: 66, stroke: "currentColor" }))
      if (days <= 14 && i < days) svg.appendChild(el("text", { x: x(at) + 2, y: 82, "font-size": 10, fill: "currentColor" }, new Date(at * 1000).toLocaleDateString(undefined, { month: "short", day: "numeric" })))
    }
    commits.forEach((commit) => {
      const marker = el("line", { x1: x(commit.at), y1: 20, x2: x(commit.at), y2: 60, stroke: "currentColor", "stroke-width": 3 })
      const minutes = commit.seconds == null ? "" : `, ${Math.round(commit.seconds / 60)} min coded since the last commit`
      marker.appendChild(el("title", {}, `${new Date(commit.at * 1000).toLocaleString()} ${commit.sha}: ${commit.message}${minutes}`))
      svg.appendChild(marker)
    })
    box.appendChild(svg)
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
    this.timer = setTimeout(() => this.persist(), 600)
  }

  async persist() {
    const overrides = {}
    this.element.querySelectorAll("input[id^='override-']").forEach((input) => { overrides[input.id.replace("override-", "")] = input.value })
    const body = {
      answers: Object.fromEntries([...this.answers].filter(([key]) => !this.autos.has(key) && !this.carried.has(key))), inputs: this.inputs || {}, outcome: this.manual || "", note: this.edited_ ? this.noteTarget.value : "",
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
      this.savedTarget.textContent = ""
    } catch {
      this.savedTarget.textContent = "Could not save the draft"
    }
  }

  answer(event) {
    const item = event.currentTarget.closest("[data-review-checklist-target='item']")
    this.answers.set(item.dataset.key, event.currentTarget.dataset.answer)
    this.manual = ""
    this.autos.delete(item.dataset.key)
    this.carried.delete(item.dataset.key)
    this.save()
    this.focusNext(item)
  }

  change(event) {
    const item = event.currentTarget.closest("[data-review-checklist-target='item']")
    this.answers.delete(item.dataset.key)
    this.manual = ""
    this.autos.delete(item.dataset.key)
    this.carried.delete(item.dataset.key)
    this.save()
    item.querySelector("[data-answer='yes']")?.focus()
  }

  // A preset sets the approved hours (a share of the claimed time, in whole steps); 100% is all of it.
  preset(event) {
    const input = document.getElementById("ship-approved-hours")
    if (!input) return
    input.value = event.currentTarget.dataset.hours
    input.dispatchEvent(new Event("input", { bubbles: true }))
  }

  pick(event) {
    this.manual = event.currentTarget.dataset.outcome
    if (this.hasMenuTarget) this.menuTarget.open = false
    this.save()
  }

  edited() {
    // Clearing the box hands it back to the automatic bullets; anything typed is the reviewer's own and is never overwritten.
    this.edited_ = this.noteTarget.value.trim() !== ""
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
      const tag = done.querySelector(".review-check__auto")
      const carried = this.carried.get(item.dataset.key)
      tag.hidden = !this.autos.has(item.dataset.key) && !carried
      tag.textContent = carried ? `(${carried})` : "(auto)"
    })
    // The Unified YSWS section opens once every required check is Yes.

    const failed = this.failed()
    const left = this.required().filter((item) => !this.answers.has(item.dataset.key)).length
    const outcome = this.outcome()
    const approve = document.getElementById(this.approveValue)
    if (approve) approve.disabled = !this.allPassed() || !this.blockersLifted()

    this.outcomeTargets.forEach((button) => {
      const on = button.dataset.outcome === outcome
      button.setAttribute("aria-checked", on)
      if (button.dataset.outcome === "approve") button.disabled = !this.allPassed() || !this.blockersLifted()
    })

    const open = outcome !== "approve"
    this.panelTarget.hidden = !open
    if (this.hasFinalTarget) this.finalTarget.hidden = open
    if (open) {
      if (!this.edited_) this.noteTarget.value = this.bullets(outcome, failed)
      this.updateCount()
    }
    this.sendTarget.textContent = SEND[outcome]
    this.sendTarget.closest(".review-split").dataset.sends = outcome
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
    // Only worth saying when the end is near (the box itself stops at the limit).
    const length = this.noteTarget.value.length
    const near = length >= this.maxValue - 30
    this.countTarget.hidden = !near
    this.countTarget.textContent = near ? `${length} of ${this.maxValue}` : ""
  }
}
