import { Controller } from "@hotwired/stimulus"

// The staff review checklist and its floating bar. Each check is open (evidence and Yes/No) until answered, then collapses to one line and focus
// moves to the next unanswered check. Answers live in the page only.
//
// The bar picks an outcome for you: Approve when every required check is Yes, Reject when a "severe" check (fraud-like) is No, Changes needed for
// any other No. Click another outcome to override (then it stays yours). Changes needed and Reject open a message box filled with one bullet per No,
// until you edit it. Send presses the real form on the page (the approve button, or the reject button after copying the message into its note),
// so hours, quests, confirmations and every server rule still apply. Approve stays disabled until every required check is Yes.
// Changes needed and Reject are two server actions with two forms: Changes needed sends the box as a to-do list (one thing per line, so no heading line),
// Reject sends it as the reason (the project can't be shipped again).
const OPENINGS = { changes: "", reject: "Rejected:" }
const NOTE_HINTS = { changes: "What should they fix?", reject: "Why is this being rejected? The teen sees this, and the project can't be shipped again." }
// The picker says WHICH outcome; the one button beside it says what pressing it does, in other words, so no word appears twice.
const SEND = { approve: "Confirm approval", changes: "Send: changes needed", reject: "Send: rejected" }

export default class extends Controller {
  static targets = ["menu", "timeline", "warning", "saved", "blocker", "final", "item", "status", "panel", "note", "noteHint", "outcome", "send"]
  static values = { activityUrl: String, approve: String, reject: String, changes: String, note: String, changesNote: String, max: Number, changesMax: Number, draftUrl: String, outcomeField: String, draft: Object, carry: Object, draftAt: String, draftBy: String, lapseUrl: String, lapseAfkUrl: String }

  connect() {
    // The outcome menu closes on a click outside it and on Escape.
    this.closeMenu = (event) => {
      if (!this.hasMenuTarget || !this.menuTarget.open) return
      if (event.type === "keydown" ? event.key === "Escape" : !this.menuTarget.contains(event.target)) this.menuTarget.open = false
    }
    document.addEventListener("click", this.closeMenu)
    document.addEventListener("keydown", this.closeMenu)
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
    const repoText = { public: "Public (checked on GitHub).", private: "GitHub says this repository is private or does not exist.", unknown: "GitHub did not answer: check it yourself.", other: "This code is not on GitHub: open the link and check it yourself." }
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

    this.drawLapse(data.lapse, data.lapse_checked !== false, data.lapse_splits || {})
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

  // The commit timeline: one block per stretch of coding, ending in the commit that closed it, then a last block for coding after the final commit.
  // Block widths are proportional to the coded hours they hold (the whole window's hours when Hackatime cannot say: equal blocks, no hours). It opens
  // fully zoomed out, the whole window fitting the width; the zoom slider widens it (the row scrolls) until each commit can be read. A block narrower
  // than its caption needs shows no caption until zoomed in; its tooltip still says everything. Lapse recordings sit on the block they fall in, at their
  // time inside it. All text goes in as text: commit messages come from GitHub.
  drawTimeline(data) {
    if (!this.hasTimelineTarget) return
    const box = this.timelineTarget
    box.replaceChildren()
    const commits = data.commits || []
    const selfReported = data.source === "self_reported" && commits.length > 0
    if (data.repo !== "public" && !selfReported) { this.evidence("timeline", data.repo === "other" ? "The commit history is only drawn for GitHub: open the link and check it yourself." : "No commit history to show."); return }
    const stats = this.cadence(data, commits)
    const note = selfReported ? "Not on GitHub: these are the times the player pressed \"I've committed\", not real commits. Open the link to check. " : ""
    const everyone = data.all_authors ? " Shows every commit in the repo: this player hasn't connected GitHub, so their own can't be picked out." : ""
    // A connected player's own list is empty but the repository has commits: their pushes carry an email GitHub cannot match to the account, so say that instead of "No commits".
    const unlinked = !commits.length && data.others_commits ? "No commits by this player's GitHub account; commits with an email not linked to GitHub don't show." : stats.text
    this.evidence("timeline", note + unlinked + everyone)
    if (stats.verdict) this.auto("timeline", stats.verdict)
    const known = !!data.spans
    const HOUR = 3600
    const blocks = commits.map((commit, i) => ({ commit, from: i ? commits[i - 1].at : data.from, to: commit.at, seconds: commit.seconds }))
    const last = commits.length ? commits[commits.length - 1].at : data.from
    blocks.push({ commit: null, from: last, to: data.to, seconds: known ? data.uncommitted || 0 : null })
    const sizes = blocks.map((block) => (known ? block.seconds : HOUR))
    const make = (tag, className, text) => { const node = document.createElement(tag); if (className) node.className = className; if (text != null) node.textContent = text; return node }
    const bar = make("div", "commit-zoom")
    const label = make("label", "commit-zoom__label", "Zoom")
    const zoom = make("input", "commit-zoom__range")
    zoom.type = "range"
    zoom.min = 1
    zoom.max = 24
    zoom.step = 0.5
    zoom.value = 1
    zoom.setAttribute("aria-label", "Zoom the commit timeline")
    label.appendChild(zoom)
    bar.appendChild(label)
    const scroller = make("div", "commit-scroller")
    box.append(bar, scroller)
    const draw = () => this.renderTimeline(scroller, blocks, sizes, data, known, parseFloat(zoom.value) || 1)
    zoom.addEventListener("input", draw)
    draw()
  }

  // One drawing of the timeline at a zoom (1 = the whole window fits the width). The fit scale is found so the block widths, each held at a floor that
  // grows with the zoom, add up to the width.
  renderTimeline(scroller, blocks, sizes, data, known, zoom) {
    const HOUR = 3600, FLOOR = 24, READABLE = 96, CAPTION = 160
    const boxWidth = scroller.clientWidth || 720
    const floor = Math.min(FLOOR * zoom, READABLE)
    const widthAt = (perSecond, minimum) => sizes.reduce((sum, size) => sum + Math.max(size * perSecond, minimum), 0)
    let low = 0, high = 1
    while (widthAt(high, FLOOR) < boxWidth && high < 1e6) high *= 2
    for (let i = 0; i < 40; i++) { const mid = (low + high) / 2; if (widthAt(mid, FLOOR) < boxWidth) low = mid; else high = mid }
    const perSecond = low * zoom
    const fmt = (seconds) => { const hours = seconds / HOUR; return hours >= 10 ? `${Math.round(hours)}h` : hours >= 1 ? `${+hours.toFixed(1)}h` : `${Math.round(seconds / 60)}m` }
    const short = (at) => new Date(at * 1000).toLocaleDateString(undefined, { month: "short", day: "numeric" })
    const make = (tag, className, text) => { const node = document.createElement(tag); if (className) node.className = className; if (text != null) node.textContent = text; return node }
    const lapse = Array.isArray(data.lapse) ? data.lapse : []
    const row = make("div", "commit-line")
    blocks.forEach((block, i) => {
      const width = Math.max(sizes[i] * perSecond, floor)
      const cell = make("div", `commit-line__cell${width < CAPTION ? " commit-line__cell--tight" : ""}`)
      cell.style.width = `${width}px`
      const bar = make("div", `commit-line__block${block.commit ? "" : " commit-line__block--open"}`)
      if (block.commit) bar.appendChild(make("span", "commit-line__date", short(block.commit.at)))
      const hours = make("span", "commit-line__hours", block.commit ? (known ? fmt(block.seconds) : "") : (known ? fmt(block.seconds) : ""))
      if (!block.commit) hours.appendChild(make("span", "commit-line__question", `${known ? " " : ""}uncommitted work?`))
      bar.appendChild(hours)
      const commit = block.commit
      bar.title = `${new Date(block.from * 1000).toLocaleString()} to ${new Date(block.to * 1000).toLocaleString()}${known ? `, ${fmt(block.seconds)} coded` : ""}${commit ? `\n${commit.short ? `${commit.short}: ` : ""}${commit.message}${typeof commit.additions === "number" ? ` (+${commit.additions} \u2212${commit.deletions})` : ""}` : ""}`
      lapse.filter((item) => item.at >= block.from && item.at < block.to).forEach((item) => {
        const mark = make("a", "commit-line__lapse")
        mark.href = item.url
        mark.target = "_blank"
        mark.rel = "noopener"
        mark.style.left = `${((item.at - block.from) / Math.max(block.to - block.from, 1)) * 100}%`
        mark.title = `Lapse: ${item.name || "timelapse"}, ${new Date(item.at * 1000).toLocaleString()}`
        bar.appendChild(mark)
      })
      cell.appendChild(bar)
      if (commit) {
        const caption = make("div", "commit-line__caption")
        caption.appendChild(make("strong", "commit-line__title", commit.message || commit.short))
        if (typeof commit.additions === "number") {
          const lines = make("span", "commit-line__lines")
          lines.appendChild(make("span", "commit-line__add", `+${commit.additions}`))
          lines.append(" ")
          lines.appendChild(make("span", "commit-line__del", `\u2212${commit.deletions}`))
          caption.appendChild(lines)
        }
        if (commit.body) caption.appendChild(make("span", "commit-line__body", commit.body))
        cell.appendChild(caption)
      }
      row.appendChild(cell)
    })
    scroller.replaceChildren(row)
  }

  // The player's published timelapses filed under one of the ship's Hackatime projects. Each is its own required check below the Lapse one: the reviewer
  // watches it to the end, painting every stretch art, code or ineligible (lapse_paint_controller.js), and the check is done by itself when it is watched
  // and fully painted. `checked` is false when the server could not tell which project each recording belongs to: then none are listed. Text goes in as
  // text: names come from Lapse.
  drawLapse(list, checked = true, splits = {}) {
    const box = this.element.querySelector('[data-evidence="lapse"]')
    if (!box) return
    this.itemTargets.filter((item) => item.dataset.recording).forEach((item) => { this.answers.delete(item.dataset.key); this.autos.delete(item.dataset.key); item.remove() })
    box.replaceChildren()
    if (!checked) { box.textContent = "Could not check which Lapse recordings belong to this ship's projects: use the Telescreen link."; return }
    if (!Array.isArray(list) || !list.length) { box.textContent = "No public Lapse recordings from this ship's projects found for this window: use the Telescreen link."; return }
    box.textContent = `${list.length} recording${list.length === 1 ? "" : "s"} below. Watch each one to the end and press 1 (art), 2 (code) or 3 (ineligible) while it plays to paint that stretch. Idle stretches are marked ineligible for you. Each recording is its own required check, done when it is watched and fully painted.`
    // The recordings are the checks now: this one only introduces them, and its bar is the total of what was painted.
    const anchor = box.closest("[data-review-checklist-target='item']")
    if (anchor) {
      anchor.dataset.required = "false"
      const buttons = anchor.querySelector(".review-check__buttons")
      if (buttons) buttons.hidden = true
    }
    window.dispatchEvent(new CustomEvent("lapse-split:lock", { detail: { locked: true } }))
    let previous = anchor
    list.forEach((row) => {
      const saved = splits[row.id]
      const item = this.recordingItem(row, saved)
      previous.after(item)
      previous = item
      if (saved?.complete) { this.answers.set(item.dataset.key, "yes"); this.autos.add(item.dataset.key) }
    })
    this.render()
  }

  // The required check for one recording: its video and paint bar (lapse_paint_controller.js) in the same markup as the server's checks.
  recordingItem(row, saved) {
    const name = row.name || "Timelapse"
    const item = document.createElement("li")
    item.className = "review-check"
    item.dataset.reviewChecklistTarget = "item"
    Object.assign(item.dataset, { key: `lapse_${row.id}`, required: "true", fail: "", severe: "false", recording: "true" })
    const open = document.createElement("div")
    open.className = "review-check__open"
    const heading = document.createElement("h3")
    heading.className = "review-check__q"
    heading.textContent = `Watched all of "${name}" and marked every stretch?`
    const evidence = document.createElement("div")
    evidence.className = "review-check__evidence"
    const link = document.createElement("a")
    link.href = row.url
    link.target = "_blank"
    link.rel = "noopener"
    const length = saved?.length || row.length || 0
    link.textContent = `${name} (${new Date(row.at * 1000).toLocaleDateString(undefined, { month: "short", day: "numeric" })}, ${Math.round(length / 60)} min of work)`
    const paint = document.createElement("div")
    paint.className = "lapse-paint"
    paint.dataset.controller = "lapse-paint"
    const values = { key: row.id, url: this.lapseUrlValue, afkUrl: this.lapseAfkUrlValue, length: Math.max(length, 1), playback: row.playback_url || "", segments: JSON.stringify(saved?.segments || []), seen: JSON.stringify(saved?.seen || []), afk: JSON.stringify(saved?.afk || []), afkKnown: Array.isArray(saved?.afk) }
    Object.entries(values).forEach(([key, value]) => { paint.setAttribute(`data-lapse-paint-${key.replace(/[A-Z]/g, (letter) => `-${letter.toLowerCase()}`)}-value`, value) })
    evidence.append(link, paint)
    open.append(heading, evidence)
    const done = document.createElement("p")
    done.className = "review-check__done"
    done.hidden = true
    done.innerHTML = '<span class="review-check__mark" aria-hidden="true"></span> <span class="review-check__label"></span> <strong class="review-check__result"></strong> <span class="review-check__auto small" hidden>(auto)</span>'
    done.querySelector(".review-check__label").textContent = `Watched and painted "${name}"`
    item.append(open, done)
    item.addEventListener("lapse-paint:state", (event) => this.recordingState(item, event.detail.complete))
    return item
  }

  // A recording is done when it is watched to the end and has no unpainted stretch; the check answers itself, and un-answers when that stops being true.
  recordingState(item, complete) {
    const key = item.dataset.key
    if (complete) { this.answers.set(key, "yes"); this.autos.add(key) } else { this.answers.delete(key); this.autos.delete(key) }
    this.render()
  }

  // Regular means a commit in each stretch of coding: none in the window is a No, and so is a single gap (or the time after the last commit) that holds
  // more than four coded hours. Without coded time (Hackatime could not say) it is a Yes when commits fall on at least half the days; otherwise the
  // reviewer decides.
  cadence(data, commits) {
    const HOUR = 3600, LIMIT = 4 * HOUR
    if (!commits.length) return { verdict: "no", text: "No commits in this window." }
    // Calendar days in the reviewer's own time zone, the same days the blocks are labeled with ("Dec 8"), not 24-hour stretches from the window's start.
    const dayOf = (at) => { const d = new Date(at * 1000); return Date.UTC(d.getFullYear(), d.getMonth(), d.getDate()) / 86400000 }
    const days = Math.max(dayOf(data.to) - dayOf(data.from) + 1, 1)
    const perDay = new Set(commits.map((commit) => dayOf(commit.at))).size
    const base = `${commits.length} commit${commits.length === 1 ? "" : "s"} on ${perDay} of ${days} day${days === 1 ? "" : "s"}`
    const gaps = commits.map((commit) => commit.seconds).filter((seconds) => typeof seconds === "number")
    if (typeof data.uncommitted === "number") gaps.push(data.uncommitted)
    if (data.spans && gaps.length) {
      const longest = Math.max(...gaps)
      const hours = (longest / HOUR).toFixed(longest >= 10 * HOUR ? 0 : 1)
      return longest > LIMIT
        ? { verdict: "no", text: `${base}. The longest stretch of coding between two commits is ${hours} h.` }
        : { verdict: "yes", text: `${base}. The longest stretch of coding between two commits is ${hours} h.` }
    }
    return { verdict: perDay * 2 >= days ? "yes" : null, text: `${base}; coded time by commit is not available for this player.` }
  }

  disconnect() {
    document.removeEventListener("click", this.closeMenu)
    document.removeEventListener("keydown", this.closeMenu)
    clearTimeout(this.timer)
  }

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

  pick(event) {
    this.manual = event.currentTarget.dataset.outcome
    if (this.hasMenuTarget) this.menuTarget.open = false
    this.save()
  }

  edited() {
    // Clearing the box hands it back to the automatic bullets; anything typed is the reviewer's own and is never overwritten.
    this.edited_ = this.noteTarget.value.trim() !== "" || !!document.activeElement?.closest(".todo-list") // typing in a to-do row is the reviewer's own, even when every row is empty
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
      ;(this.panelTarget.querySelector(".todo-list:not([hidden]) input") || this.noteTarget).focus()
      return
    }
    const changes = outcome === "changes"
    document.getElementById(changes ? this.changesNoteValue : this.noteValue).value = this.noteTarget.value.trim()
    document.getElementById(changes ? this.changesValue : this.rejectValue)?.click()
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

  // A quest's check is also its confirmation in the approve form: Yes ticks it (the bonus pays), anything else unticks it.
  syncQuests() {
    this.itemTargets.forEach((item) => {
      if (!item.dataset.questId) return
      const box = document.getElementById(`confirm-quest-${item.dataset.questId}`)
      if (box && !box.disabled) box.checked = this.answers.get(item.dataset.key) === "yes"
    })
  }

  render() {
    this.syncQuests()
    this.itemTargets.forEach((item) => {
      const answer = this.answers.get(item.dataset.key)
      item.querySelector(".review-check__open").hidden = !!answer && !item.dataset.recording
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
      if (button.dataset.outcome === "approve") {
        button.disabled = !this.allPassed() || !this.blockersLifted()
        button.title = button.disabled ? (this.allPassed() ? "Something stands in the way of approving" : `${left} required ${left === 1 ? "check" : "checks"} left`) : ""
      }
    })

    const open = outcome !== "approve"
    this.panelTarget.hidden = !open
    if (this.hasFinalTarget) this.finalTarget.hidden = open
    if (open) {
      if (!this.edited_) {
        this.noteTarget.value = this.bullets(outcome, failed)
        this.offered = new Set(failed.map((item) => item.dataset.key))
      } else if (outcome === "changes") this.mergeTodos(failed)
      if (this.hasNoteHintTarget) this.noteHintTarget.textContent = NOTE_HINTS[outcome]
      this.noteTarget.setAttribute("aria-label", NOTE_HINTS[outcome])
      this.noteTarget.maxLength = this.limitFor(outcome)
      this.panelTarget.dispatchEvent(new CustomEvent("todo-list:mode", { detail: { on: outcome === "changes" } }))
      this.updateCount()
    }
    this.sendTarget.textContent = SEND[outcome]
    this.sendTarget.closest(".review-split").dataset.sends = outcome
    this.sendTarget.disabled = outcome === "approve" && (!this.allPassed() || !this.blockersLifted())

    this.statusTarget.textContent = failed.length
      ? `${failed.length} of ${this.itemTargets.length} failed`
      : left > 0 ? `${left} required ${left === 1 ? "check" : "checks"} left` : "All required checks passed"
  }

  // After the reviewer has typed in the list, a check newly answered No still adds its to-do (at the end), and a check flipped back off No takes
  // its line away if the line is still as it was added. Their own rows and wording are kept; a line they deleted is not put back for the same check.
  mergeTodos(failed) {
    const norm = (text) => text.replace(/^\s*-\s*/, "").replace(/\s+/g, " ").trim().toLowerCase()
    if (!this.offered) this.offered = new Set(failed.map((item) => item.dataset.key))
    let lines = this.noteTarget.value.split("\n")
    const failing = new Set(failed.map((item) => item.dataset.key))
    this.itemTargets.forEach((item) => {
      const key = item.dataset.key
      if (!this.offered.has(key) || failing.has(key) || !item.dataset.fail) return
      this.offered.delete(key)
      if (failed.some((other) => other.dataset.fail && norm(other.dataset.fail) === norm(item.dataset.fail))) return // another failed check asks for the same to-do
      lines = lines.filter((line) => norm(line) !== norm(item.dataset.fail))
    })
    failed.forEach((item) => {
      const key = item.dataset.key
      if (this.offered.has(key) || !item.dataset.fail) return
      this.offered.add(key)
      if (!lines.some((line) => norm(line) === norm(item.dataset.fail))) lines.push(`- ${item.dataset.fail}`)
    })
    const text = lines.filter((line, index) => line.trim() !== "" || index < lines.length - 1).join("\n").replace(/^\n+/, "")
    if (text !== this.noteTarget.value) this.noteTarget.value = text.slice(0, this.limitFor("changes"))
  }

  // The longest note for an outcome: a to-do list has room for every failed check; a rejection's reason is shorter.
  limitFor(outcome) { return outcome === "changes" ? this.changesMaxValue : this.maxValue }

  bullets(outcome, failed) {
    if (!failed.length) return ""
    // The same to-do from two checks (a check about last time's to-do and the check it repeats) is listed once: trimmed, any case.
    const seen = new Set()
    failed = failed.filter((item) => { const key = item.dataset.fail.replace(/\s+/g, " ").trim().toLowerCase(); return seen.has(key) ? false : seen.add(key) })
    const opening = OPENINGS[outcome] ? `${OPENINGS[outcome]}\n` : ""
    let text = `${opening}${failed.map((item) => `- ${item.dataset.fail}`).join("\n")}`
    const max = this.limitFor(outcome)
    while (text.length > max && text.includes("\n- ")) text = text.slice(0, text.lastIndexOf("\n- "))
    return text.slice(0, max)
  }

  // The counter lives in the box (char_limit_controller.js); programmatic changes to the note ask it to look again.
  updateCount() {
    this.noteTarget.closest("[data-controller~='char-limit']")?.dispatchEvent(new CustomEvent("char-limit:refresh"))
    this.panelTarget.dispatchEvent(new CustomEvent("todo-list:load"))
  }
}
