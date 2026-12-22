import { Controller } from "@hotwired/stimulus"

// The staff review checklist and its floating bar. Each check is open (evidence and Yes/No) until answered, then collapses to one line and focus
// moves to the next unanswered check. Answers live in the page only.
//
// The bar picks an outcome for you: Approve when every required check is Yes, Reject when a "severe" check (today only the AI check: over a third AI breaks the rule) is No, Changes needed for
// any other No. Click another outcome to override (then it stays yours). Changes needed and Reject open a message box filled with one bullet per No,
// until you edit it. Send presses the real form on the page (the approve button, or the reject button after copying the message into its note),
// so hours, quests, confirmations and every server rule still apply. Approve stays disabled until every required check is Yes.
// Changes needed and Reject are two server actions with two forms: Changes needed sends the box as a to-do list (one thing per line, so no heading line),
// Reject sends it as the reason (the project can't be shipped again).
const OPENINGS = { changes: "", reject: "Rejected:" }
const NOTE_HINTS = { changes: "", reject: "Why is this being rejected? The teen sees this, and the project can't be shipped again." }
// The note box keeps a spoken name for screen readers; for Changes needed the name is all there is, no visible hint.
const NOTE_LABELS = { changes: "What should they fix?", reject: NOTE_HINTS.reject }
// The same box carries an approval's optional message to the player. It is plain text and its words are kept apart from the Changes needed / Reject note
// (this.approveText and this.noteText), so switching outcomes never moves words from one to the other.
const APPROVE_PLACEHOLDER = "Say something nice"
// The picker says WHICH outcome; the one button beside it says what pressing it does, in other words, so no word appears twice.
const SEND = { approve: "Confirm approval", changes: "Send: changes needed", reject: "Send: rejected" }

export default class extends Controller {
  static targets = ["menu", "timeline", "warning", "saved", "blocker", "final", "item", "status", "panel", "note", "noteHint", "noteLabel", "outcome", "send", "problem", "nextTime", "nextTimeField"]
  static values = { activityUrl: String, readmeUrl: String, fraudUrl: String, approve: String, reject: String, changes: String, note: String, changesNote: String, max: Number, approvalMax: Number, changesMax: Number, draftUrl: String, outcomeField: String, draft: Object, defaultReject: String, carry: Object, draftAt: String, draftBy: String, lapseUrl: String, lapseAfkUrl: String }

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
    this.approveText = document.getElementById("ship-approval-message")?.value || "" // the approval's message; what a refused send brought back, until the draft says otherwise
    this.noteText = "" // the Changes needed / Reject note while the box shows the approval message
    this.boxMode = "note" // which of the two the box holds right now: "note" or "approve"
    // Checks the server could answer itself (data-auto="yes|no") start answered; the reviewer can change them.
    this.autos = new Set()
    this.itemTargets.forEach((item) => {
      if (item.dataset.auto) {
        this.answers.set(item.dataset.key, item.dataset.auto)
        this.autos.add(item.dataset.key)
      }
    })
    this.restoreDraft()
    this.defaultToReject()
    this.applySuggestions()
    this.applyCarry()
    this.render()
    this.loadActivity()
    this.loadReadme()
    this.loadFraud()
  }

  // A possible double claim (the server sends the reason): the page opens on Reject with that reason in the box, nothing sent. The reviewer's own
  // pick or note is kept; a pre-review's to-dos (a note an agent wrote, recorded in suggested_fields) are not theirs and give way to it.
  defaultToReject() {
    if (!this.defaultRejectValue || this.manual) return
    const draft = this.draftValue || {}
    const theirs = typeof draft.note === "string" && draft.note !== "" && draft.note !== (draft.suggested_fields || {}).note
    if (theirs) return
    this.manual = "reject"
    this.noteTarget.value = this.defaultRejectValue
    this.edited_ = true
  }

  // This controller connects before the to-do list inside it, so the first render's mode and load events reached no one. When the list connects it
  // says so, and gets the state the first render settled on (the saved draft's rows show on first paint, not after the page's fetches return).
  todoReady() {
    if (this.todoOn === undefined) return
    this.panelTarget.dispatchEvent(new CustomEvent("todo-list:mode", { detail: { on: this.todoOn } }))
    this.panelTarget.dispatchEvent(new CustomEvent("todo-list:load"))
  }

  // The README, rendered and sanitized on the server, shown inline in the README check (a closed <details> still holds it, so nothing is fetched twice).
  async loadReadme() {
    const body = this.element.querySelector("[data-readme]")
    if (!body || !this.readmeUrlValue) return
    const say = (text) => { body.textContent = text; body.classList.add("field__hint") }
    try {
      const response = await fetch(this.readmeUrlValue, { headers: { Accept: "application/json" }, credentials: "same-origin" })
      if (!response.ok) throw new Error(response.status)
      const data = await response.json()
      if (data.status === "missing") return say("GitHub found no README in this repository (or the repository is private).")
      if (data.status === "unsupported") return say("The repository link is not a GitHub repository, so the README can't be shown here: open the link above.")
      if (data.status !== "ok") return say("GitHub did not answer: open the README yourself.")
      body.classList.remove("field__hint")
      body.innerHTML = data.html || ""
      if (!body.textContent.trim() && !body.querySelector("img")) say("The README is empty.")
    } catch {
      say("Could not load the README: open it on GitHub.")
    }
  }

  // Fraudy's check of each Hackatime project, as evidence under the Hackatime check (it never answers that check). Polled every five seconds while the server says a
  // check is still running, for up to six minutes. Every server string goes in with textContent.
  async loadFraud() {
    this.fraudBox = this.element.querySelector('[data-evidence="fraud"]')
    if (!this.fraudBox || !this.fraudUrlValue) return
    this.fraudSince = Date.now()
    await this.fetchFraud("GET")
  }

  async fetchFraud(method) {
    clearTimeout(this.fraudTimer)
    let data
    try {
      const options = { method, headers: { Accept: "application/json" }, credentials: "same-origin" }
      if (method === "POST") options.headers["X-CSRF-Token"] = document.querySelector("meta[name='csrf-token']")?.content || ""
      const response = await fetch(this.fraudUrlValue, options)
      if (!response.ok) throw new Error(response.status)
      data = await response.json()
    } catch {
      return this.drawFraud({ failed: true })
    }
    if (!this.element.isConnected) return
    const slow = data.pending && Date.now() - this.fraudSince > 6 * 60 * 1000
    this.drawFraud(data, slow)
    if (data.pending && !slow) this.fraudTimer = setTimeout(() => this.fetchFraud("GET"), 5000)
  }

  recheckFraud() {
    this.fraudSince = Date.now()
    this.fetchFraud("POST")
  }

  // Fraudy's answer is drawn in two places. The Hackatime project pills at the top of the check come from the server (with hidden figure slots and its icons): a scored
  // project's pill takes its fraud level's color, shows [person] human, [robot] AI and [!] what Fraudy would count, and becomes a link to Fraudy; a project still being
  // checked shows a small clock. Under the pills this box holds only what a pill cannot say (no heartbeats, an error, no id, no GitHub), one line while anything is
  // still running, the key to the icons, and "Check again". Every server string goes in with textContent.
  drawFraud(data, slow = false) {
    const box = this.fraudBox
    if (!box) return
    this.fraudHint ||= box.querySelector("[data-fraud-key]")
    const make = (tag, className, text) => { const node = document.createElement(tag); if (className) node.className = className; if (text != null) node.textContent = text; return node }
    const nameChip = (name) => { const chip = make("span", "badge chip-name", name); chip.dataset.variant = "name"; return chip }
    box.replaceChildren()
    box.classList.remove("field__hint")
    if (data.enabled === false) { box.hidden = true; this.drawFraudChips([], slow); return }
    const rows = data.failed ? [] : data.checks || []
    this.drawFraudChips(rows, slow)
    const line = (...parts) => { const p = document.createElement("p"); parts.forEach((part, index) => { if (index) p.append(" "); p.append(part) }); box.appendChild(p) }
    if (data.failed) {
      line("Could not reach the fraud check.")
    } else if (rows.some((row) => row.state === "unavailable")) {
      line("No Hackatime id for this player, so Fraudy can't check.")
    } else if (rows.some((row) => row.state === "no_repo")) {
      line(rows[0].message || "The code isn't on GitHub, so Fraudy can't check.")
    } else if (!rows.length) {
      line("No linked Hackatime project for Fraudy to check.")
    } else {
      if (rows.some((row) => row.state === "pending" || row.state === "none")) line(slow ? "Fraudy is taking too long." : "Checking with Fraudy. This can take a couple of minutes.")
      rows.forEach((row) => {
        if (row.state === "no_heartbeats") line(nameChip(row.project), "Fraudy found no heartbeats for this project.")
        if (row.state === "error") line(nameChip(row.project), `Fraudy could not check this: ${row.message || "no reason given"}`)
      })
      // The key to the icons only when a pill carries them; otherwise just the reminder that the tiers are not a verdict.
      if (rows.some((row) => row.state === "scored") && this.fraudHint) { this.fraudHint.hidden = false; box.appendChild(this.fraudHint) }
      else box.appendChild(make("p", "field__hint", "From Fraudy. Unusual is not proof: you still decide."))
    }
    // Nothing can be checked without a Hackatime id, a GitHub repository or a project, so there is nothing to ask again.
    if (!data.failed && (!rows.length || rows.some((row) => row.state === "unavailable" || row.state === "no_repo"))) return
    const button = make("button", "btn", "Check again")
    button.type = "button"
    button.dataset.variant = "cream"
    button.dataset.size = "sm"
    button.addEventListener("click", () => this.recheckFraud())
    const wrap = document.createElement("p")
    wrap.appendChild(button)
    box.appendChild(wrap)
  }

  // The pills: each one is matched to its project by the exact name the server put on it (data-fraud-project). Anything but a score leaves the pill neutral.
  drawFraudChips(rows, slow) {
    this.element.querySelectorAll("[data-fraud-project]").forEach((chip) => {
      const row = rows.find((candidate) => candidate.project === chip.dataset.fraudProject)
      const text = (chip.firstChild?.textContent || chip.dataset.fraudProject).trim()
      const slots = Object.fromEntries([...chip.querySelectorAll("[data-fraud-slot]")].map((slot) => [slot.dataset.fraudSlot, slot]))
      Object.values(slots).forEach((slot) => { slot.hidden = true })
      ;["fraud", "fraudTitle"].forEach((key) => delete chip.dataset[key])
      ;["href", "target", "rel", "title", "aria-label"].forEach((name) => chip.removeAttribute(name))
      if (!row) return
      if ((row.state === "pending" || row.state === "none") && !slow) {
        slots.checking.hidden = false
        chip.title = "Checking with Fraudy"
        return chip.setAttribute("aria-label", `${text}. Checking with Fraudy.`)
      }
      if (row.state !== "scored") return
      const figures = { human: row.human_short, ai: row.ai_short, total: row.total_short }
      const shown = Object.entries(figures).filter(([, value]) => value)
      shown.forEach(([key, value]) => { slots[key].querySelector("[data-fraud-figure]").textContent = value; slots[key].hidden = false })
      if (row.prediction) chip.dataset.fraud = row.prediction
      const said = [figures.human && `${figures.human} human`, figures.ai && `${figures.ai} AI`, figures.total && `Fraudy would count ${figures.total}`].filter(Boolean).join(", ")
      const title = `${row.label}. ${said ? `${said}. ` : ""}Opens in Fraudy.`
      chip.title = title
      chip.setAttribute("aria-label", `${text}. ${title}`)
      if (row.url) { chip.href = row.url; chip.target = "_blank"; chip.rel = "noopener" }
    })
    this.markFigureWraps()
    if (!this.figureWrapObserver) { this.figureWrapObserver = new ResizeObserver(() => this.markFigureWraps()); this.figureWrapObserver.observe(this.element) }
  }

  // A pill whose figures have wrapped to a line of their own marks it, so the divider (which sets the ship's own hours apart from Fraudy's figures) is not left starting that line.
  markFigureWraps() {
    this.element.querySelectorAll("[data-fraud-project]").forEach((chip) => {
      const figures = chip.querySelector(".fraud-figs")
      if (!figures || !chip.firstChild) return chip.removeAttribute("data-figs-wrapped")
      const range = document.createRange()
      range.selectNodeContents(chip.firstChild)
      const rects = range.getClientRects()
      const lastLine = rects.length ? rects[rects.length - 1] : null
      const wrapped = lastLine && figures.getBoundingClientRect().top >= lastLine.bottom - 2
      chip.toggleAttribute("data-figs-wrapped", Boolean(wrapped))
    })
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
    // What the page saw, kept with the draft: the server keeps it with the decision, and the Unified YSWS justification reads it back.
    this.inputs = {
      ...(typeof data.readme === "number" ? { readme: data.readme } : {}),
      ...(Array.isArray(data.commits) ? { commits: data.commits.length, commits_self_reported: data.source === "self_reported" } : {}),
      ...(data.repo ? { repo: data.repo } : {}),
      ...(data.originality?.status ? { originality: data.originality.status } : {})
    }
    const carry = this.carryValue || {}
    if (typeof data.readme === "number" && carry.readme === data.readme) this.carry("readme", "")
    this.evidence("public_repo", repoText[data.repo] || repoText.unknown)
    if (data.repo === "public") this.auto("public_repo", "yes")
    if (data.repo === "private") this.auto("public_repo", "no")

    const original = data.originality || {}
    // The flags are one sentence ("a; b."), and each note (what could not be checked, the player's other records) is a sentence of its own.
    const flags = original.flags || []
    const notes = (original.notes || []).map((note) => ` ${note}.`).join("")
    this.evidence("original", original.status === "flagged" ? `Flagged automatically: ${flags.join("; ")}.${notes}` : `Nothing found against it.${notes}`)
    if (original.status === "flagged") this.auto("original", "no")
    if (original.status === "clear") this.auto("original", "yes")

    this.drawLapse(data.lapse, data.lapse_checked !== false, data.lapse_splits || {})
    this.drawTimeline(data)
    this.render()
  }

  // A pre-review's answers (Claude, through the admin MCP server: Ships::ReviewDraft.suggest!) start answered, collapsed and tagged "(Claude: reason)";
  // the reviewer changes one with the usual Change button. A check the reviewer answered in the draft keeps their answer, and one the server answered
  // itself (data-auto) keeps the server's. Suggestions are never sent
  // back as the reviewer's answers: the server keeps them, minus the ones the reviewer answers or takes back (`dismissed`).
  applySuggestions() {
    this.suggested = new Map()
    this.dismissed = new Set()
    const draft = this.draftValue || {}
    const human = draft.answers || {}
    const reasons = draft.reasons || {}
    Object.entries(draft.suggested || {}).forEach(([key, answer]) => {
      if (key in human || this.autos.has(key) || !["yes", "no"].includes(answer) || !this.itemTargets.some((item) => item.dataset.key === key)) return
      this.answers.set(key, answer)
      this.suggested.set(key, reasons[key] ? `Claude: ${reasons[key]}` : "Claude")
    })
  }

  // A suggestion the reviewer answers or changes is theirs from then on.
  forgetSuggestion(key) {
    if (this.suggested.delete(key)) this.dismissed.add(key)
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
    // The player force-pushed the default branch, so GitHub's own history for it starts late; the earlier commits shown come from before the push.
    const pushes = Array.isArray(data.force_pushes) ? data.force_pushes : []
    const restored = pushes.reduce((sum, push) => sum + push.restored, 0)
    const dates = pushes.map((push) => new Date(push.at * 1000).toLocaleDateString(undefined, { month: "short", day: "numeric" })).join(" and ")
    const pushed = pushes.length ? ` The default branch was force-pushed on ${dates}; ${restored} earlier commit${restored === 1 ? " is" : "s are"} shown from before it.` : ""
    this.evidence("timeline", note + unlinked + everyone + pushed)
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
    const values = { key: row.id, url: this.lapseUrlValue, afkUrl: this.lapseAfkUrlValue, length: Math.max(length, 1), playback: row.playback_url || "", segments: JSON.stringify(saved?.segments || []), seen: JSON.stringify(saved?.seen || []), afk: JSON.stringify(saved?.afk || []), afkKnown: Array.isArray(saved?.afk), savedAt: saved?.saved_at || 0 }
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
    this.figureWrapObserver?.disconnect()
    clearTimeout(this.fraudTimer)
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
    if (typeof draft.approval_message === "string" && draft.approval_message) this.approveText = draft.approval_message
    if (this.hasNextTimeFieldTarget && typeof draft.next_time_todos === "string" && draft.next_time_todos) {
      this.nextTimeFieldTarget.value = draft.next_time_todos
      this.nextTimeTarget.dispatchEvent(new CustomEvent("todo-list:load")) // the rows were built from an empty box before the draft came back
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
      button.className = "btn"
      button.dataset.variant = "cream"
      button.dataset.size = "sm"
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
      answers: Object.fromEntries([...this.answers].filter(([key]) => !this.autos.has(key) && !this.carried.has(key) && !this.suggested.has(key))), dismissed: [...this.dismissed], inputs: { ...(this.inputs || {}), checks: Object.fromEntries(this.answers) }, outcome: this.manual || "", note: this.edited_ ? this.currentNote() : "", approval_message: this.currentApproval(), next_time_todos: this.hasNextTimeFieldTarget ? this.nextTimeFieldTarget.value : "",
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
    this.forgetSuggestion(item.dataset.key)
    this.save()
    const bare = event.currentTarget.dataset.answer === "no" && item.dataset.questId && this.boxMode === "approve" ? this.bareQuestLine(item.dataset.questTitle) : null
    if (bare) this.cursorAt(bare.end)
    else this.focusNext(item)
  }

  change(event) {
    const item = event.currentTarget.closest("[data-review-checklist-target='item']")
    this.answers.delete(item.dataset.key)
    this.manual = ""
    this.autos.delete(item.dataset.key)
    this.carried.delete(item.dataset.key)
    this.forgetSuggestion(item.dataset.key)
    this.save()
    item.querySelector("[data-answer='yes']")?.focus()
  }

  pick(event) {
    this.manual = event.currentTarget.dataset.outcome
    if (this.hasMenuTarget) this.menuTarget.open = false
    this.save()
  }

  // The two texts the box can hold, whichever one it shows now.
  currentNote() { return this.boxMode === "note" ? this.noteTarget.value : this.noteText }
  currentApproval() { return this.boxMode === "approve" ? this.noteTarget.value : this.approveText }

  // Moves the box between the note and the approval's message when the outcome changes sides: what it holds is put away, and the other text comes back.
  swapBox(mode) {
    if (mode === this.boxMode) return
    if (this.boxMode === "note") this.noteText = this.noteTarget.value
    else this.approveText = this.noteTarget.value
    this.boxMode = mode
    this.noteTarget.value = mode === "approve" ? this.approveText : this.noteText
  }

  // The real approve form carries the message.
  syncApproval() {
    const field = document.getElementById("ship-approval-message")
    if (field) field.value = this.currentApproval().trim()
  }

  // An approval's message starts with one line per quest answered No ("The "X" quest wasn't counted because <why>."), so the player is told. The reason is
  // the pre-review's, when it said No itself; otherwise the line stops at "because " for the reviewer to finish. The lines follow the answers only while the box
  // holds nothing but them (or nothing): once the reviewer has typed in it, it is theirs and is never overwritten.
  questMessage() {
    const reasons = (this.draftValue || {}).reasons || {}
    const suggested = (this.draftValue || {}).suggested || {}
    const lines = this.failed().filter((item) => item.dataset.questId).map((item) => {
      const reason = suggested[item.dataset.key] === "no" ? String(reasons[item.dataset.key] || "").replace(/\s+/g, " ").trim().replace(/[.\s]+$/, "") : ""
      return `The "${item.dataset.questTitle}" quest wasn't counted because ${reason}${reason ? "." : ""}`
    })
    return lines.join("\n")
  }

  syncQuestMessage() {
    const auto = this.questMessage()
    const same = (a, b) => a.trimEnd() === b.trimEnd()
    if (this.autoApprove === undefined) this.autoApprove = same(this.approveText, auto) ? auto : "" // a restored message that is exactly the lines is still theirs to follow
    if (!same(this.approveText, this.autoApprove)) return
    this.autoApprove = auto
    if (same(this.approveText, auto)) return
    this.approveText = auto.slice(0, this.approvalMaxValue)
    if (this.boxMode === "approve") this.noteTarget.value = this.approveText
  }

  // The first quest line in the message that still ends at "because" with nothing after it: { title, end: where its text ends in the box }.
  bareQuestLine(title) {
    const text = this.currentApproval()
    let offset = 0
    for (const line of text.split("\n")) {
      const match = line.match(/^The "(.*)" quest wasn't counted because\s*$/)
      if (match && (title === undefined || match[1] === title)) return { title: match[1], end: offset + line.replace(/\s+$/, "").length + 1 }
      offset += line.length + 1
    }
    return null
  }

  cursorAt(position) {
    const end = Math.min(position, this.noteTarget.value.length)
    this.noteTarget.focus()
    this.noteTarget.setSelectionRange(end, end)
  }

  // A to-do for next time (its own list, kept in its textarea by todo_list_controller): saved with the rest of the draft.
  nextTimeEdited() { this.save() }

  edited() {
    if (this.boxMode === "approve") {
      this.approveText = this.noteTarget.value
      this.syncApproval()
      this.updateCount()
      this.problem("")
      return this.save()
    }
    // Clearing the box hands it back to the automatic bullets; anything typed is the reviewer's own and is never overwritten.
    this.edited_ = this.noteTarget.value.trim() !== "" || !!document.activeElement?.closest(".todo-list") // typing in a to-do row is the reviewer's own, even when every row is empty
    this.updateCount()
    this.problem("")
    this.save()
  }

  async send() {
    const outcome = this.outcome()
    if (outcome === "approve") {
      const button = document.getElementById(this.approveValue)
      if (!button || button.disabled) return
      const bare = this.bareQuestLine()
      if (bare) {
        this.problem(`Say why the "${bare.title}" quest wasn't counted.`)
        this.cursorAt(bare.end)
        return
      }
      this.problem("")
      // The decision clears the draft, so the final answers are saved first: the server keeps them with the approval.
      clearTimeout(this.timer)
      this.syncApproval()
      await this.persist()
      button.click()
      return
    }
    this.problem("")
    if (!this.noteTarget.value.trim()) {
      this.problem(outcome === "changes" ? "Add at least one to-do before sending." : "Write a reason before sending.")
      ;(this.panelTarget.querySelector(":scope > .todo-list:not([hidden]) textarea") || this.noteTarget).focus()
      return
    }
    const changes = outcome === "changes"
    const note = document.getElementById(changes ? this.changesNoteValue : this.noteValue)
    const submit = document.getElementById(changes ? this.changesValue : this.rejectValue)
    // The real form is out of sight, so a browser check on it would fail without a word: say here what is missing or what would stop it.
    if (!note || !submit) return this.problem("This page is missing the form that sends this outcome. Reload it, and tell Armand if it happens again.")
    note.value = this.noteTarget.value.trim()
    const invalid = [...submit.form.elements].find((field) => field.willValidate && !field.checkValidity())
    if (invalid) return this.problem(`Can't send: ${invalid.validationMessage || "a field is not valid"}${invalid.labels?.[0] ? ` (${invalid.labels[0].textContent.trim()})` : ""}.`)
    submit.click()
  }

  // Why Send did nothing, next to the button; empty text clears it.
  problem(text) {
    if (!this.hasProblemTarget) return
    this.problemTarget.hidden = !text
    this.problemTarget.textContent = text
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

  // The hours were lowered (the slider shows the deflation reason box and makes it required) and the box is empty: the server refuses that, and the
  // Unified YSWS justification needs the reason, so Approve waits for it.
  reasonMissing() {
    const input = document.getElementById("ship-approved-hours-reason")
    return !!input && input.required && !input.closest("[hidden]") && input.value.trim() === ""
  }

  allPassed() { return this.required().every((item) => this.answers.get(item.dataset.key) === "yes") }

  // The outcome the bar is on: the reviewer's pick, else the one the answers point to (Approve until something is answered No). A quest answered No
  // means "approve without this quest" (its box stays unticked, so it pays nothing): it never moves the outcome by itself.
  outcome() {
    if (this.manual) return this.manual
    const failed = this.failed()
    if (failed.some((item) => item.dataset.severe === "true")) return "reject"
    return failed.some((item) => !item.dataset.questId) ? "changes" : "approve"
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
      const suggested = this.suggested.get(item.dataset.key)
      tag.hidden = !this.autos.has(item.dataset.key) && !carried && !suggested
      tag.textContent = suggested ? `(${suggested})` : carried ? `(${carried})` : "(auto)"
    })
    // The Unified YSWS section opens once every required check is Yes.

    const failed = this.failed()
    const left = this.required().filter((item) => !this.answers.has(item.dataset.key)).length
    const outcome = this.outcome()
    const approve = document.getElementById(this.approveValue)
    const blocked = !this.allPassed() || !this.blockersLifted() || this.reasonMissing()
    if (approve) approve.disabled = blocked

    this.outcomeTargets.forEach((button) => {
      const on = button.dataset.outcome === outcome
      button.setAttribute("aria-checked", on)
      if (button.dataset.outcome === "approve") {
        button.disabled = blocked
        button.title = button.disabled ? (!this.allPassed() ? `${left} required ${left === 1 ? "check" : "checks"} left` : this.blockersLifted() ? "Write the deflation reason: why the hours were lowered" : "Something stands in the way of approving") : ""
      }
    })

    const open = outcome !== "approve"
    this.swapBox(open ? "note" : "approve")
    this.panelTarget.hidden = false
    if (this.hasFinalTarget) this.finalTarget.hidden = open
    if (this.hasNextTimeTarget) {
      const was = this.nextTimeTarget.hidden
      this.nextTimeTarget.hidden = open
      if (was && !open) this.nextTimeTarget.dispatchEvent(new CustomEvent("autogrow:refresh", { bubbles: true })) // rows built while hidden have no height yet
    }
    if (!open) {
      if (this.hasNoteHintTarget) this.noteHintTarget.hidden = true
      this.noteTarget.removeAttribute("aria-label") // the visible label names it
      if (this.hasNoteLabelTarget) {
        this.noteLabelTarget.htmlFor = this.noteTarget.id // the to-do list points labels at its first row while it is on
        this.noteLabelTarget.hidden = false
      }
      this.noteTarget.placeholder = APPROVE_PLACEHOLDER
      this.noteTarget.maxLength = this.approvalMaxValue
      this.todoOn = false
      this.panelTarget.dispatchEvent(new CustomEvent("todo-list:mode", { detail: { on: false } }))
      this.syncQuestMessage()
      this.syncApproval()
      this.updateCount()
    } else {
      if (this.hasNoteLabelTarget) this.noteLabelTarget.hidden = true
      this.noteTarget.placeholder = ""
    }
    if (open) {
      if (!this.edited_) {
        this.noteTarget.value = this.bullets(outcome, failed)
        this.offered = new Set(failed.map((item) => item.dataset.key))
      } else if (outcome === "changes") this.mergeTodos(failed)
      if (this.hasNoteHintTarget) {
        this.noteHintTarget.textContent = NOTE_HINTS[outcome]
        this.noteHintTarget.hidden = !NOTE_HINTS[outcome]
      }
      this.noteTarget.setAttribute("aria-label", NOTE_LABELS[outcome])
      this.noteTarget.maxLength = this.limitFor(outcome)
      this.todoOn = outcome === "changes"
      this.panelTarget.dispatchEvent(new CustomEvent("todo-list:mode", { detail: { on: this.todoOn } }))
      this.updateCount()
    }
    this.sendTarget.textContent = SEND[outcome]
    this.sendTarget.closest(".review-split").dataset.sends = outcome
    this.sendTarget.disabled = outcome === "approve" && blocked
    this.sendTarget.title = outcome === "approve" && this.allPassed() && this.blockersLifted() && this.reasonMissing() ? "Write the deflation reason: why the hours were lowered" : ""

    this.statusTarget.textContent = failed.length
      ? `${failed.length} of ${this.itemTargets.length} failed`
      : left > 0 ? `${left} required ${left === 1 ? "check" : "checks"} left` : outcome === "approve" && this.reasonMissing() ? "Write the deflation reason: the hours were lowered" : "All required checks passed"
  }

  // After the reviewer has typed in the list, a check newly answered No still adds its to-do (at the end), and a check flipped back off No takes
  // its line away if the line is still as it was added. Their own rows and wording are kept; a line they deleted is not put back for the same check.
  mergeTodos(failed) {
    const norm = (text) => text.replace(/^\s*-\s*/, "").replace(/\s+/g, " ").trim().toLowerCase()
    if (!this.offered) this.offered = new Set(failed.map((item) => item.dataset.key))
    let lines = this.noteTarget.value.split("\n") // a break inside one to-do is U+2028 here (todo_list_controller), so it stays one line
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
      if (!lines.some((line) => norm(line) === norm(item.dataset.fail))) lines.push(`- ${this.wire(item.dataset.fail)}`)
    })
    const text = lines.filter((line, index) => line.trim() !== "" || index < lines.length - 1).join("\n").replace(/^\n+/, "")
    if (text !== this.noteTarget.value) this.noteTarget.value = text.slice(0, this.limitFor("changes"))
  }

  // A to-do the page asks for that has a line break in it (a to-do carried from last time) as one line of the note: the break is U+2028.
  wire(text) { return text.replace(/\s*\r?\n\s*/g, "\u2028") }

  // The longest note for an outcome: a to-do list has room for every failed check; a rejection's reason is shorter.
  limitFor(outcome) { return outcome === "changes" ? this.changesMaxValue : this.maxValue }

  bullets(outcome, failed) {
    if (!failed.length) return ""
    // The same to-do from two checks (a check about last time's to-do and the check it repeats) is listed once: trimmed, any case.
    const seen = new Set()
    failed = failed.filter((item) => { const key = item.dataset.fail.replace(/\s+/g, " ").trim().toLowerCase(); return seen.has(key) ? false : seen.add(key) })
    const opening = OPENINGS[outcome] ? `${OPENINGS[outcome]}\n` : ""
    let text = `${opening}${failed.map((item) => `- ${this.wire(item.dataset.fail)}`).join("\n")}`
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
