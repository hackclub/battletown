import { Controller } from "@hotwired/stimulus"

// One Lapse recording on the review page: its video, and under it a timeline bar the length of the recording (in real tracked seconds: the video is a sped-up
// timelapse, so video time is mapped to real time by ratio). While the video plays the reviewer presses 1 (art), 2 (code) or 3 (ineligible) and from then on the
// stretch the playhead passes is painted that color, until another key (0 stops). Playing a stretch again with another key repaints it. What the player has
// actually watched is kept too. Idle (AFK) stretches found by the server are painted ineligible before the reviewer starts, hatched, and can be painted over.
// A recording is complete when it is watched to the end and has no unpainted stretch: that is its required check on the review page (lapse-paint:state).
// Saves go to the server a moment after each change (the review page's autosave), which answers with the ship's new Lapse totals.
const KEYS = { 1: "art", 2: "code", 3: "off" }
const LABELS = { art: "Art", code: "Code", off: "Ineligible" }
const GAP = 2 // seconds left unpainted or unwatched that do not matter (rounding, the edge of a frame)

// The recording whose keys are live: the last one played or clicked.
let active = null
// AFK detection reads a whole video on the server, so the page's recordings are checked one after another, never all at once.
let afkQueue = Promise.resolve()

export const paintRange = (list, start, end, kind) => {
  const out = []
  list.forEach(([a, b, k]) => {
    if (b <= start || a >= end) { out.push([a, b, k]); return }
    if (a < start) out.push([a, start, k])
    if (b > end) out.push([end, b, k])
  })
  if (kind) out.push([start, end, kind])
  out.sort((x, y) => x[0] - y[0])
  const merged = []
  out.forEach((seg) => {
    const last = merged[merged.length - 1]
    if (last && last[2] === seg[2] && seg[0] - last[1] < 0.01) last[1] = Math.max(last[1], seg[1])
    else merged.push([...seg])
  })
  return merged
}

export const union = (list) => {
  const sorted = list.map(([a, b]) => [a, b]).sort((x, y) => x[0] - y[0])
  const merged = []
  sorted.forEach(([a, b]) => {
    const last = merged[merged.length - 1]
    if (last && a <= last[1] + 0.01) last[1] = Math.max(last[1], b)
    else merged.push([a, b])
  })
  return merged
}

export const covered = (list) => union(list).reduce((sum, [a, b]) => sum + (b - a), 0)

export const hasGap = (list, length) => {
  let cursor = 0
  for (const [a, b] of union(list)) {
    if (a - cursor > GAP) return true
    cursor = Math.max(cursor, b)
  }
  return length - cursor > GAP
}

export default class extends Controller {
  static values = { key: String, url: String, afkUrl: String, length: Number, playback: String, segments: Array, seen: Array, afk: Array, afkKnown: Boolean }

  connect() {
    this.segments = this.segmentsValue.map((seg) => [...seg])
    this.seen = this.seenValue.map((range) => [...range])
    this.afk = this.afkKnownValue ? this.afkValue.map((range) => [...range]) : []
    this.afkKnown = this.afkKnownValue
    this.afkState = this.afkKnown ? "done" : (this.afkUrlValue ? "checking" : "off")
    this.paint = null
    this.lastT = null
    this.build()
    this.draw()
    this.onKey = (event) => this.key(event)
    document.addEventListener("keydown", this.onKey)
    if (!this.afkKnown && this.afkUrlValue && this.playbackValue) this.detectAfk()
    else if (!this.afkKnown) { this.afkState = "off"; this.draw() }
    this.announce()
  }

  disconnect() {
    document.removeEventListener("keydown", this.onKey)
    clearTimeout(this.timer)
    if (active === this) active = null
  }

  build() {
    this.video = null
    if (this.playbackValue) {
      this.video = document.createElement("video")
      this.video.controls = true
      this.video.preload = "metadata"
      this.video.src = this.playbackValue
      this.video.className = "lapse-item__video"
      ;["play", "pointerdown", "focus"].forEach((name) => this.video.addEventListener(name, () => { active = this }))
      this.video.addEventListener("play", () => { this.lastT = this.now() })
      this.video.addEventListener("timeupdate", () => this.tick())
      this.video.addEventListener("pause", () => { this.tick(); this.lastT = null; this.flush() })
      this.video.addEventListener("seeking", () => { this.lastT = null })
      this.video.addEventListener("seeked", () => { this.lastT = this.video.paused ? null : this.now() })
      this.video.addEventListener("ended", () => this.finish())
      this.element.appendChild(this.video)
    }
    this.bar = document.createElement("div")
    this.bar.className = "lapse-paint__bar"
    this.bar.addEventListener("pointerdown", (event) => this.seek(event))
    this.layer = document.createElement("div")
    this.layer.className = "lapse-paint__segs"
    this.head = document.createElement("span")
    this.head.className = "lapse-paint__head"
    this.bar.append(this.layer, this.head)
    this.legend = document.createElement("p")
    this.legend.className = "lapse-paint__legend"
    this.status = document.createElement("p")
    this.status.className = "lapse-paint__status"
    this.status.setAttribute("aria-live", "polite")
    this.note = document.createElement("p")
    this.note.className = "lapse-paint__note"
    this.element.append(this.bar, this.legend, this.status, this.note)
    if (!this.video) {
      const button = document.createElement("button")
      button.type = "button"
      button.className = "btn btn--sm"
      button.textContent = "I watched all of it on Lapse"
      button.addEventListener("click", () => { this.seen = [[0, this.lengthValue]]; this.changed() })
      this.element.append(button)
    }
    this.element.addEventListener("pointerdown", () => { active = this })
  }

  // Real seconds into the recording at the playhead.
  now() {
    const video = this.video
    return video && video.duration > 0 ? (video.currentTime / video.duration) * this.lengthValue : 0
  }

  tick() {
    const t = this.now()
    this.head.style.left = `${(t / this.lengthValue) * 100}%`
    if (!this.video || (this.video.paused && !this.video.ended)) return
    const last = this.lastT
    // Playing but not yet counting (it just started or was skipped to): count from here.
    if (last === null) { this.lastT = t; return }
    if (t <= last) { this.lastT = t; return }
    // A jump this big is a skip, not playing: not watched, not painted.
    if (t - last > this.lengthValue * 0.05 + 5) { this.lastT = t; return }
    this.cover(last, t)
    this.lastT = t
  }

  finish() {
    if (this.lastT !== null) this.cover(this.lastT, this.lengthValue)
    this.lastT = null
    this.flush()
  }

  cover(start, end) {
    this.seen = union([...this.seen, [start, end]])
    if (this.paint) this.segments = paintRange(this.segments, start, end, this.paint)
    this.changed()
  }

  key(event) {
    if (active !== this || event.metaKey || event.ctrlKey || event.altKey) return
    const target = event.target
    if (target instanceof HTMLElement && (target.closest("input, textarea, select, [contenteditable='true']"))) return
    if (event.key === "0") { this.paint = null } else if (KEYS[event.key]) { this.paint = KEYS[event.key] } else return
    event.preventDefault()
    // Painting starts where the playhead is now.
    if (this.video && !this.video.paused) this.lastT = this.now()
    this.draw()
  }

  seek(event) {
    if (!this.video || !(this.video.duration > 0)) return
    const rect = this.bar.getBoundingClientRect()
    this.video.currentTime = Math.min(Math.max((event.clientX - rect.left) / rect.width, 0), 1) * this.video.duration
  }

  isComplete() {
    return hasGap([...this.segments.map(([a, b]) => [a, b]), ...this.afk], this.lengthValue) === false && hasGap(this.seen, this.lengthValue) === false
  }

  changed() {
    this.draw()
    this.announce()
    // At most one save every few seconds while it plays (a timer that restarted on every change would never fire); pausing saves at once.
    if (!this.timer) this.timer = setTimeout(() => this.flush(), 3000)
  }

  announce() {
    this.element.dispatchEvent(new CustomEvent("lapse-paint:state", { bubbles: true, detail: { key: this.keyValue, complete: this.isComplete() } }))
  }

  pct(seconds) { return Math.min(100, Math.round((seconds / this.lengthValue) * 100)) }

  draw() {
    const length = this.lengthValue || 1
    const span = (start, end, cls, title) => {
      const node = document.createElement("span")
      node.className = `lapse-paint__seg lapse-paint__seg--${cls}`
      node.style.left = `${(start / length) * 100}%`
      node.style.width = `${((end - start) / length) * 100}%`
      if (title) node.title = title
      return node
    }
    const nodes = this.afk.map(([a, b]) => span(a, b, "afk", "Idle: found by automatic AFK detection"))
    this.segments.forEach(([a, b, kind]) => nodes.push(span(a, b, kind, LABELS[kind])))
    this.layer.replaceChildren(...nodes)
    const keys = Object.entries(KEYS).map(([key, kind]) => `<kbd>${key}</kbd> <span class="lapse-paint__chip lapse-paint__chip--${kind}${this.paint === kind ? " is-on" : ""}">${LABELS[kind]}</span>`)
    this.legend.innerHTML = `${keys.join(" ")} <kbd>0</kbd> Stop <span class="lapse-paint__now">${this.paint ? `Painting ${LABELS[this.paint].toLowerCase()} as it plays` : "Not painting: press 1, 2 or 3 while it plays"}</span>`
    const watched = covered(this.seen), painted = covered([...this.segments.map(([a, b]) => [a, b]), ...this.afk])
    this.status.textContent = this.isComplete() ? "Watched and painted: done." : watched < 1 ? "Not watched yet." : `Watched ${this.pct(watched)}%, painted ${this.pct(painted)}%. Watch to the end and paint every stretch.`
    this.status.dataset.state = this.isComplete() ? "done" : watched < 1 ? "unwatched" : "partial"
    const afkTotal = covered(this.afk)
    this.note.textContent = { checking: "Checking for idle (AFK) stretches...", off: "Automatic AFK detection is not available for this recording: paint idle stretches as ineligible yourself.", done: afkTotal > 0 ? `AFK detection marked ${Math.round(afkTotal / 60)} min as ineligible (hatched). Paint over it if it was real work.` : "AFK detection found no idle stretches." }[this.afkState]
  }

  detectAfk() {
    afkQueue = afkQueue.then(() => this.runAfk())
  }

  async runAfk() {
    try {
      const response = await fetch(this.afkUrlValue, { method: "POST", headers: { "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content || "", Accept: "application/json", "Content-Type": "application/json" }, body: JSON.stringify({ timelapse_id: this.keyValue, length_seconds: Math.round(this.lengthValue) }) })
      const answer = await response.json()
      if (!response.ok || !answer.available) { this.afkState = "off"; this.draw(); return }
      this.afk = (answer.afk || []).map((range) => [...range])
      this.afkKnown = true
      this.afkState = "done"
      this.draw()
      this.announce()
      this.totals(answer)
    } catch (error) {
      this.afkState = "off"
      this.draw()
    }
  }

  // One save at a time: a save asked for while another is out goes after it, with everything painted by then.
  async flush() {
    clearTimeout(this.timer)
    this.timer = null
    if (!this.urlValue) return
    if (this.saving) { this.again = true; return }
    this.saving = true
    try {
      const body = new URLSearchParams({ timelapse_id: this.keyValue, length_seconds: Math.round(this.lengthValue), segments: JSON.stringify(this.segments), seen: JSON.stringify(this.seen) })
      const response = await fetch(this.urlValue, { method: "PATCH", headers: { "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content || "", Accept: "application/json" }, body })
      const answer = await response.json()
      if (!response.ok) { this.note.textContent = answer.error || "Not saved"; return }
      this.totals(answer)
    } catch (error) {
      this.note.textContent = "Not saved: check your connection"
    } finally {
      this.saving = false
      if (this.again) { this.again = false; this.flush() }
    }
  }

  // The ship's new Lapse totals: the total bar shows them and the approved-hours slider works out the cap.
  totals(answer) {
    const detail = { cut: answer.lapse_cut, coding: answer.lapse_coding }
    window.dispatchEvent(new CustomEvent("lapse-split:totals", { detail }))
    window.dispatchEvent(new CustomEvent("lapse-split:change", { detail }))
  }
}
