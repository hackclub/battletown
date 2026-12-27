import { Controller } from "@hotwired/stimulus"
import { enter, leave, nudge, pop, reduced, relocate, reveal, shown } from "controllers/ship_motion"

// The ship form. Every section is an element with data-key; this decides, from what is in the form right now, which are finished, files each under "Not done"
// or "Done" (a section being typed in stays put until the player leaves it), keeps the "What's left" list and the counts, switches the Submit buttons on when
// nothing is left, asks the server for the automatic link checks, and saves the form as a draft while it is filled in (no Save draft button; only a failure
// is ever shown). Everything the server enforces is still enforced by the server: this only guides.
export default class extends Controller {
  static targets = ["item", "openList", "doneList", "openCount", "leftCount", "barCount", "left", "submit", "banner", "bannerText", "checks", "repo", "demo", "confirm", "shots", "shotsConfirm", "shotsConfirmText", "sameShot", "chips", "noQuests", "addMenu", "quest", "sheet"]
  static values = { checksUrl: String, tutorialMin: Number, maxQuests: Number }

  connect() {
    this.checks = {}
    this.saving = false
    this.dirty = false
    this.failures = 0
    this.ready = false // the first draw of the page is never animated
    this.element.dataset.settling = "1"
    this.element.querySelectorAll("textarea").forEach((area) => this.grow(area))
    this.layout(true)
    this.askChecks(0)
    this.element.dataset.shipFormReady = "1"
    this.ready = true
    requestAnimationFrame(() => requestAnimationFrame(() => { delete this.element.dataset.settling }))
  }

  disconnect() {
    clearTimeout(this.saveTimer)
    clearTimeout(this.checkTimer)
    if (this.checkAbort) this.checkAbort.abort()
  }

  // ---- events -------------------------------------------------------------------------------------------------------------------------------

  touched(event) {
    if (event.target.tagName === "TEXTAREA") this.grow(event.target)
    if (event.target === this.repoTarget || event.target === this.demoTarget) this.askChecks(600)
    if (event.type === "change" && event.target.matches("input[type=checkbox]:checked, input[type=radio]:checked") && !event.target.classList.contains("visually-hidden")) pop(event.target)
    this.layout()
    this.scheduleSave(event.type === "change" ? 300 : 900)
  }

  shotChanged() {
    this.layout()
    this.scheduleSave(200)
  }

  // Leaving a section files it (the move waits until the cursor is out of it, so typing never loses its place).
  left() { setTimeout(() => this.layout(true), 0) }

  clicked(event) {
    if (this.hasAddMenuTarget && this.addMenuTarget.open && !this.addMenuTarget.contains(event.target)) this.addMenuTarget.open = false
  }

  change(event) {
    const button = event.currentTarget
    const item = button.closest("[data-key]")
    const panel = item.querySelector(".ship-item__edit")
    const editing = item.dataset.editing === "1"
    button.setAttribute("aria-expanded", String(!editing))
    button.textContent = editing ? "Change" : "Done"
    if (editing) {
      // The editor folds away first; the section is only filed (it may move back to Not done) once it is closed.
      leave(panel, { done: () => { delete item.dataset.editing } }).then((ok) => { if (ok) { button.focus({ preventScroll: true }); this.layout(true) } })
      return
    }
    item.dataset.editing = "1"
    enter(panel)
    item.querySelector("input:not([type=hidden]):not([type=checkbox]):not([type=radio]), textarea")?.focus({ preventScroll: true })
    this.layout(true)
  }

  // ---- going to a section from "What's left" --------------------------------------------------------------------------------------------------

  goto(event) {
    event.preventDefault()
    const item = this.itemTargets.find((other) => other.dataset.key === event.currentTarget.dataset.key)
    if (item) this.show(item)
  }

  // The phone bar's "N to do": the first section still open.
  goFirst() {
    const first = [...this.openListTarget.querySelectorAll(":scope > [data-key]")].find((item) => item.dataset.met === "0" && !this.off(item))
    if (first) this.show(first)
  }

  show(item) {
    item.scrollIntoView({ behavior: reduced() ? "auto" : "smooth", block: "center" })
    this.focusFirst(item)
    item.removeAttribute("data-flash")
    void item.offsetWidth
    item.dataset.flash = "1"
    clearTimeout(item.flashTimer)
    item.flashTimer = setTimeout(() => { delete item.dataset.flash }, 650)
  }

  // The first thing the player still has to do in the section: an empty field, or the tick when the field is fine.
  focusFirst(item) {
    const pick = (selector) => item.querySelector(selector)
    let target
    switch (item.dataset.key) {
      case "notes": target = pick("input[name='notes_done[]']:not(:checked)"); break
      case "shots": target = this.shotCount() === 0 ? [...item.querySelectorAll(".ship-shot:not([hidden]) .ship-shot__add")].find((add) => add.offsetParent) : pick("input[name='confirm[shots]']"); break
      case "code": target = (!this.value("input[name='project[repo_url]']", item) || this.failed("repo")) ? pick("input[name='project[repo_url]']") : pick("input[name='confirm[readme]']"); break
      case "play": target = (!this.value("input[name='project[demo_url]']", item) || this.failed("loads")) ? pick("input[name='project[demo_url]']") : pick("input[name='confirm[playable]']"); break
      case "tutorial": target = item.querySelector("input[name='project[based_on_tutorial]']:checked") ? pick("textarea[name='ship[made_it_own]']") : pick("input[name='project[based_on_tutorial]']"); break
      default: target = pick("textarea, input:not([type=hidden])")
    }
    target?.focus({ preventScroll: true })
  }

  submitted(event) {
    clearTimeout(this.saveTimer)
    if (this.saving) {
      event.preventDefault()
      this.afterSave = () => this.element.requestSubmit(event.submitter)
    }
  }

  retry() { this.save() }

  // ---- quests -------------------------------------------------------------------------------------------------------------------------------

  addQuest(event) {
    if (this.questTargets.filter((box) => box.checked).length >= this.maxQuestsValue) return
    this.setQuest(event.currentTarget.dataset.id, true)
    if (this.hasAddMenuTarget) this.addMenuTarget.open = false
  }

  dropQuest(event) { this.setQuest(event.currentTarget.dataset.id, false) }

  setQuest(id, on) {
    const box = this.element.querySelector(`#quest-pick-${id}`)
    if (!box) return
    box.checked = on
    this.layout(true)
    this.scheduleSave(200)
  }

  syncQuests() {
    if (!this.hasChipsTarget) return
    const boxes = this.questTargets
    const count = boxes.filter((box) => box.checked).length
    const instant = !this.ready
    boxes.forEach((box) => {
      const id = box.dataset.id
      reveal(this.chipsTarget.querySelector(`[data-quest-chip="${id}"]`), box.checked, { size: false, instant })
      const option = this.chipsTarget.querySelector(`[data-quest-option="${id}"]`)
      if (option) reveal(option, !box.checked, { instant })
      const writeUp = this.itemTargets.find((item) => item.dataset.questId === id)
      if (writeUp) reveal(writeUp, box.checked, { instant })
    })
    reveal(this.noQuestsTarget, count === 0, { size: false, instant })
    if (this.hasAddMenuTarget) reveal(this.addMenuTarget, !(count >= this.maxQuestsValue || boxes.every((box) => box.checked)), { size: false, instant })
  }

  // A section that is hidden, or on its way out, is not part of the list.
  off(item) { return !shown(item) }

  // ---- what is finished ---------------------------------------------------------------------------------------------------------------------

  value(selector, root = this.element) { return (root.querySelector(selector)?.value || "").trim() }

  shotCount() { return this.element.querySelectorAll(".ship-shot[data-state='saved'], .ship-shot[data-state='picked']").length }

  failed(...keys) { return keys.map((key) => this.checks[key]).find((item) => item && item.state === "fail" && item.blocker) }

  // {ok, todo} for one section. `todo` is the line in "What's left".
  status(item) {
    const ticked = (name) => this.element.querySelector(`input[type=checkbox][name='confirm[${name}]']`)?.checked
    switch (item.dataset.key) {
      case "notes": {
        const boxes = [...item.querySelectorAll("input[name='notes_done[]']")]
        return { ok: boxes.every((box) => box.checked), todo: "Tick what the reviewer asked" }
      }
      case "built": return { ok: this.value("textarea[name='ship[description]']", item).length > 0, todo: "What you built" }
      case "shots": {
        const count = this.shotCount()
        return { ok: count > 0 && !!ticked("shots"), todo: count > 0 ? "Tick what the screenshot shows" : "Add a screenshot" }
      }
      case "code": {
        if (!this.value("input[name='project[repo_url]']", item)) return { ok: false, todo: "Add your GitHub link" }
        const bad = this.failed("repo", "readme")
        if (bad) return { ok: false, todo: bad.fail_label }
        return { ok: !!ticked("readme"), todo: "README says how to run it" }
      }
      case "play": {
        if (!this.value("input[name='project[demo_url]']", item)) return { ok: false, todo: "Add your play link" }
        const bad = this.failed("loads")
        if (bad) return { ok: false, todo: bad.fail_label }
        return { ok: !!ticked("playable"), todo: "Play link is up to date" }
      }
      case "tutorial": {
        const picked = item.querySelector("input[name='project[based_on_tutorial]']:checked")
        if (!picked) return { ok: false, todo: "Answer the tutorial question" }
        if (picked.value !== "true") return { ok: true, todo: "" }
        const own = this.value("textarea[name='ship[made_it_own]']", item).replace(/\s+/g, " ").length
        return { ok: own >= this.tutorialMinValue, todo: "Say what you made your own" }
      }
      default:
        if (item.dataset.questId) {
          if (this.off(item)) return { ok: true, todo: "" }
          return { ok: this.value("textarea", item).length > 0, todo: item.dataset.label }
        }
        return { ok: true, todo: "" }
    }
  }

  summary(item) {
    if (item.hasAttribute("data-no-summary")) return null
    const short = (url) => url.replace(/^https?:\/\//, "").replace(/\/$/, "")
    switch (item.dataset.key) {
      case "name": return this.value("input[name='project[name]']", item)
      case "shots": { const n = this.shotCount(); return `${n} ${n === 1 ? "screenshot" : "screenshots"}` }
      case "code": return short(this.value("input[name='project[repo_url]']", item))
      case "play": return short(this.value("input[name='project[demo_url]']", item))
      case "tutorial": return item.querySelector("input[name='project[based_on_tutorial]']:checked")?.value === "true" ? "Started from one" : "Your own idea"
      case "notes": return "Ticked"
      default: return this.value("textarea", item)
    }
  }

  layout(settle = false) {
    this.syncQuests()
    this.syncShots()
    const lines = {}
    let left = 0
    this.itemTargets.forEach((item) => {
      const { ok, todo } = this.status(item)
      const active = !this.off(item)
      item.dataset.met = ok ? "1" : "0"
      if (active && !ok) left += 1
      lines[item.dataset.key] = { ok: ok || !active, todo }
      const text = this.summary(item)
      const label = item.querySelector("[data-summary]")
      if (label && text !== null) label.textContent = text
      const wants = item.hasAttribute("data-always-done") || (ok && active && !item.hasAttribute("data-pinned")) ? "done" : "open"
      const holding = item.dataset.editing === "1" || (!settle && item.contains(document.activeElement))
      // A section on its way out stays where it is: moving it would cancel the fold-away and leave it on the page (a finished quest removed by its chip).
      if (active && item.dataset.state !== wants && !holding && !item.relocating) this.moveItem(item, wants)
    })
    this.updateLeft(lines, left)
  }

  // A finished section folds away where it is, then grows in under the other heading. Focus follows it, or goes to the next thing to do.
  moveItem(item, wants) {
    const focused = item.contains(document.activeElement) ? document.activeElement : null
    const place = () => {
      item.dataset.state = wants
      this.file(item)
      if (focused) this.restoreFocus(item, focused)
    }
    if (!this.ready || reduced() || !item.isConnected) { place(); return }
    item.relocating = true
    relocate(item, place).finally(() => { item.relocating = false; this.layout() })
  }

  restoreFocus(item, focused) {
    focused.focus({ preventScroll: true })
    if (item.contains(document.activeElement)) return
    const change = item.querySelector(".ship-item__change")
    if (change && change.offsetParent) { change.focus({ preventScroll: true }); return }
    const next = [...this.openListTarget.querySelectorAll(":scope > [data-key]")].find((other) => other !== item && other.dataset.met === "0" && !this.off(other))
    if (next) this.focusFirst(next)
  }

  file(item) {
    const list = item.dataset.state === "done" ? this.doneListTarget : this.openListTarget
    if (item.parentElement === list) return
    const order = Number(item.dataset.order)
    const after = [...list.querySelectorAll(":scope > [data-key]")].find((other) => Number(other.dataset.order) > order)
    list.insertBefore(item, after || null)
  }

  syncShots() {
    if (!this.hasShotsTarget) return
    const instant = !this.ready
    let shownEmpty = false
    this.shotsTarget.querySelectorAll(".ship-shot").forEach((tile) => {
      const empty = tile.dataset.state === "empty"
      reveal(tile, !(empty && shownEmpty), { size: false, instant })
      if (empty) shownEmpty = true
    })
    const count = this.shotCount()
    reveal(this.shotsConfirmTarget, count > 0, { instant })
    this.shotsConfirmTextTarget.textContent = count > 1 ? "These screenshots show my project running" : "This screenshot shows my project running"
  }

  updateLeft(lines, left) {
    this.leftTarget.querySelectorAll("[data-todo]").forEach((li) => {
      const line = lines[li.dataset.todo]
      if (!line) { li.dataset.met = "1"; return }
      li.dataset.met = line.ok ? "1" : "0"
      if (line.todo) li.querySelector(".ship-left__text").textContent = line.todo
    })
    this.say(this.openCountTarget, left === 0 ? "All done" : `${left} to do`)
    this.say(this.leftCountTarget, left === 0 ? "Ready" : `${left} to go`)
    this.say(this.barCountTarget, left === 0 ? "All done" : `${left} to do`)
    ;[this.openCountTarget, this.leftCountTarget, this.barCountTarget].forEach((pill) => { pill.dataset.zero = left === 0 ? "1" : "0" })
    this.barCountTarget.disabled = left === 0
    // A button the pre-ship warnings locked (the repository holds no project files) stays locked whatever is ticked.
    this.submitTargets.forEach((button) => { button.disabled = left > 0 || button.dataset.preshipLocked === "1" })
  }

  // A count that changes nudges into place instead of jumping.
  say(pill, text) {
    if (pill.textContent === text) return
    pill.textContent = text
    if (this.ready) nudge(pill)
  }

  grow(area) {
    if (CSS.supports("field-sizing", "content")) return
    area.style.height = "auto"
    area.style.height = `${area.scrollHeight + 2}px`
  }

  // ---- automatic checks ---------------------------------------------------------------------------------------------------------------------

  askChecks(delay) {
    clearTimeout(this.checkTimer)
    const repo = this.repoTarget.value.trim()
    const demo = this.demoTarget.value.trim()
    if (!this.link(repo) && !this.link(demo)) {
      this.checks = {}
      this.drawChecks("idle")
      return
    }
    this.drawChecks("pending")
    this.checkTimer = setTimeout(() => this.runChecks(repo, demo), delay)
  }

  link(text) { return /^https:\/\/[^\s/]+\.[^\s/]+(\/\S*)?$/i.test(text) }

  async runChecks(repo, demo) {
    if (this.checkAbort) this.checkAbort.abort()
    this.checkAbort = new AbortController()
    const url = new URL(this.checksUrlValue, window.location.origin)
    if (this.link(repo)) url.searchParams.set("repo_url", repo)
    if (this.link(demo)) url.searchParams.set("demo_url", demo)
    try {
      const response = await fetch(url, { headers: { Accept: "application/json" }, signal: this.checkAbort.signal, credentials: "same-origin" })
      if (!response.ok) throw new Error(String(response.status))
      const data = await response.json()
      this.checks = Object.fromEntries(data.items.map((item) => [item.key, item]))
    } catch (error) {
      if (error.name === "AbortError") return
      this.checks = {} // a check that cannot be made says nothing, and never blocks
    }
    this.drawChecks("done")
  }

  drawChecks(mode) {
    const groups = { code: ["repo", "readme", "readme_link", "commits"], play: ["loads"] }
    this.checksTargets.forEach((list) => {
      const keys = groups[list.dataset.group]
      const field = list.dataset.group === "code" ? this.repoTarget : this.demoTarget
      let wanted = []
      if (this.link(field.value.trim())) {
        if (mode === "pending") wanted = keys.map((key) => ({ key, state: "pending", text: "Checking…" }))
        else wanted = keys.flatMap((key) => {
          const item = this.checks[key]
          if (!item || item.state === "unchecked") return []
          return [ { key, state: item.state, text: item.state === "ok" ? item.label : item.fail_label } ]
        })
      }
      this.syncRows(list, keys, wanted)
    })
    this.layout()
  }

  // Lines that stay are updated in place; new ones grow in, ones that are no longer wanted fold away (the list closes up with them: data-clear).
  syncRows(list, keys, wanted) {
    const instant = !this.ready
    const have = new Map([...list.children].filter((li) => shown(li)).map((li) => [li.dataset.check, li]))
    const names = new Set(wanted.map((row) => row.key))
    have.forEach((li, key) => { if (!names.has(key)) reveal(li, false, { instant, remove: true }) })
    if (wanted.length) delete list.dataset.clear
    else list.dataset.clear = "1"
    wanted.forEach(({ key, state, text }) => {
      const li = have.get(key)
      if (li) { this.updateRow(li, state, text); return }
      const row = this.row(state, text, key)
      const later = [...list.children].find((other) => keys.indexOf(other.dataset.check) > keys.indexOf(key))
      list.insertBefore(row, later || null)
      if (!instant) enter(row)
    })
  }

  row(state, text, key) {
    const li = document.createElement("li")
    li.className = `ship-check ship-check--${state}`
    li.dataset.check = key
    const mark = document.createElement("span")
    mark.className = "ship-check__mark"
    mark.setAttribute("aria-hidden", "true")
    mark.innerHTML = this.markFor(state)
    const label = document.createElement("span")
    label.textContent = text
    li.append(mark, label)
    return li
  }

  updateRow(li, state, text) {
    const label = li.lastElementChild
    if (label.textContent !== text) label.textContent = text
    const className = `ship-check ship-check--${state}`
    if (li.className === className) return
    li.className = className
    const mark = li.firstElementChild
    mark.innerHTML = this.markFor(state)
    if (this.ready && state !== "pending") pop(mark)
  }

  markFor(state) {
    if (state === "ok") return this.glyph("M21.19 5.47a1 1 0 0 1 0 1.41L9.95 18.12a1.1 1.1 0 0 1-1.56 0l-5.59-5.59a1 1 0 1 1 1.42-1.41l4.95 4.95L19.78 5.47a1 1 0 0 1 1.41 0Z")
    if (state === "fail") return this.glyph("m12 13.41 5.66 5.66a1 1 0 0 0 1.41-1.41L13.41 12l5.66-5.66a1 1 0 0 0-1.41-1.41L12 10.59 6.34 4.93A1 1 0 0 0 4.93 6.34L10.59 12l-5.66 5.66a1 1 0 1 0 1.41 1.41z")
    return ""
  }

  glyph(path) { return `<svg viewBox="0 0 24 24" width="12" height="12" focusable="false"><path fill="currentColor" d="${path}"/></svg>` }

  // ---- autosave -----------------------------------------------------------------------------------------------------------------------------

  scheduleSave(delay) {
    this.dirty = true
    clearTimeout(this.saveTimer)
    this.saveTimer = setTimeout(() => this.save(), delay)
  }

  // Urlencoded when no file is chosen (the server throttles multipart posts), multipart only to carry a chosen picture.
  body() {
    const hasFile = [...this.element.querySelectorAll("input[type=file]")].some((input) => input.files.length > 0)
    const data = new FormData(this.element)
    for (const name of ["project[repo_url]", "project[demo_url]"]) {
      const value = (data.get(name) || "").toString().trim()
      if (value && !this.link(value)) data.delete(name) // a half-typed link is not saved
    }
    data.set("ship_action", "draft")
    data.set("autosave", "1")
    if (hasFile) return { body: data, headers: {} }
    const params = new URLSearchParams()
    for (const [key, value] of data.entries()) if (typeof value === "string") params.append(key, value)
    return { body: params, headers: { "Content-Type": "application/x-www-form-urlencoded" } }
  }

  async save() {
    clearTimeout(this.saveTimer)
    if (this.saving) { this.again = true; return }
    this.saving = true
    this.dirty = false
    const { body, headers } = this.body()
    const token = document.querySelector("meta[name='csrf-token']")?.content
    try {
      const response = await fetch(this.element.action, { method: "POST", body, headers: { Accept: "application/json", "X-CSRF-Token": token || "", ...headers }, credentials: "same-origin" })
      if (response.ok) await this.saved(await response.json())
      else if (response.status === 422) { const data = await response.json().catch(() => ({})); this.fail(`Couldn't save your changes. ${(data.errors || [])[0] || ""}`.trim()) }
      else if (response.status === 409) { const data = await response.json().catch(() => ({})); this.fail("This project already has a ship in progress.", data.open_path) }
      else if (response.status === 503 && this.failures < 3) { this.failures += 1; this.again = true; setTimeout(() => this.finish(), 1500); return }
      else this.fail("Couldn't save your changes.")
    } catch (error) {
      this.fail("Couldn't save your changes.")
    }
    this.finish()
  }

  finish() {
    this.saving = false
    const next = this.afterSave
    this.afterSave = null
    if (next && !shown(this.bannerTarget)) return next()
    if (this.again) { this.again = false; this.save() }
  }

  fail(text, link) {
    this.bannerTextTarget.textContent = `${text} `
    if (link) {
      const a = document.createElement("a")
      a.href = link
      a.textContent = "Open it."
      this.bannerTextTarget.append(a)
    }
    reveal(this.bannerTarget, true, { instant: !this.ready })
  }

  async saved(data) {
    this.failures = 0
    reveal(this.bannerTarget, false)
    if (data.update_path && !this.element.dataset.saved) {
      this.element.dataset.saved = "1"
      this.element.action = data.update_path
      let method = this.element.querySelector("input[name=_method]")
      if (!method) {
        method = document.createElement("input")
        method.type = "hidden"
        method.name = "_method"
        this.element.prepend(method)
      }
      method.value = "patch"
      // Rails makes a form's CSRF token for its own address and method: the draft's address needs its own.
      const token = this.element.querySelector("input[name=authenticity_token]")
      if (token && data.csrf) token.value = data.csrf
      this.element.querySelectorAll("input[name=from]").forEach((input) => input.remove())
      if (data.edit_path) history.replaceState(null, "", data.edit_path)
    }
    const byPosition = Object.fromEntries((data.images || []).map((image) => [image.position, image]))
    this.element.querySelectorAll(".ship-shot").forEach((tile) => {
      this.application.getControllerForElementAndIdentifier(tile, "ship-shot")?.settle(byPosition[Number(tile.dataset.position)] || null)
    })
    if (this.hasSameShotTarget) reveal(this.sameShotTarget, data.same_shot === true, { instant: !this.ready })
    this.layout()
  }
}
