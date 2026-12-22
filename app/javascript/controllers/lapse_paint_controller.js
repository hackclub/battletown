import { Controller } from "@hotwired/stimulus"

// One Lapse recording on the review page: its video, and under it a timeline bar the length of the recording (in real tracked seconds: the video is a sped-up
// timelapse, so video time is mapped to real time by ratio). While the video plays the reviewer presses 1 (art), 2 (code) or 3 (ineligible) and from then on the
// stretch the playhead passes is painted that color, until another key (0 stops). Playing a stretch again with another key repaints it. What the player has
// actually watched is kept too. Idle (AFK) stretches found by the server are painted ineligible before the reviewer starts, hatched, and can be painted over.
// A recording is complete when it is watched to the end and has no unpainted stretch: that is its required check on the review page (lapse-paint:state).
// Saves go to the server a moment after each change (the review page's autosave), which answers with the ship's new Lapse totals.
const KEYS = { 1: "art", 2: "code", 3: "off" }
const LABELS = { art: "Art", code: "Code", off: "Ineligible" }
const SPEEDS = [1, 2, 4, 8]
const SEEK_STEP = 5 // seconds of video the arrow keys jump
// The icons the player's buttons draw: play is the Save Point pack's play.svg, the rest are drawn to match it (the pack has no pause or fullscreen yet). Built here because the controls are made in script.
const svg = (inner) => `<svg class="icon" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24" aria-hidden="true" focusable="false">${inner}</svg>`
const corners = (d) => svg(`<path fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" d="${d}"/>`)
const ICONS = {
  play: svg('<path fill="currentColor" fill-rule="evenodd" d="M7.575 5.708a62.407 62.407 0 0 0-.302 6.287c0 2.801.17 4.997.302 6.289a62.713 62.713 0 0 0 5.595-2.887 62.704 62.704 0 0 0 5.296-3.401 62.886 62.886 0 0 0-5.295-3.405 62.882 62.882 0 0 0-5.596-2.883M5.67 4.76a1.469 1.469 0 0 1 2.04-1.177c1.062.454 3.442 1.533 6.462 3.276 3.021 1.744 5.146 3.267 6.069 3.958.788.591.79 1.763.001 2.356-.914.687-3.013 2.19-6.07 3.956-3.06 1.766-5.412 2.832-6.464 3.28-.906.387-1.92-.2-2.038-1.177-.138-1.142-.396-3.735-.396-7.237 0-3.5.257-6.092.396-7.235"/>'),
  pause: svg('<path fill="currentColor" d="M7 4h2.5A1.5 1.5 0 0 1 11 5.5v13A1.5 1.5 0 0 1 9.5 20H7a1.5 1.5 0 0 1-1.5-1.5v-13A1.5 1.5 0 0 1 7 4m7.5 0H17a1.5 1.5 0 0 1 1.5 1.5v13A1.5 1.5 0 0 1 17 20h-2.5a1.5 1.5 0 0 1-1.5-1.5v-13A1.5 1.5 0 0 1 14.5 4"/>'),
  expand: corners("M4 9V5a1 1 0 0 1 1-1h4M15 4h4a1 1 0 0 1 1 1v4M20 15v4a1 1 0 0 1-1 1h-4M9 20H5a1 1 0 0 1-1-1v-4"),
  shrink: corners("M9 4v4a1 1 0 0 1-1 1H4M20 9h-4a1 1 0 0 1-1-1V4M15 20v-4a1 1 0 0 1 1-1h4M4 15h4a1 1 0 0 1 1 1v4")
}
const clock = (seconds) => {
  const whole = Math.max(0, Math.floor(seconds || 0))
  return `${Math.floor(whole / 60)}:${String(whole % 60).padStart(2, "0")}`
}
const GAP = 2 // seconds left unpainted or unwatched that do not matter (rounding, the edge of a frame)
// Before 2026-12-22 a paint key or a speed change restarted the count at the playhead, so the stretch played since the last timeupdate (about a quarter of a
// second of video per speed step: two seconds at 8x) was left unwatched and unpainted. Recordings saved before the fix shipped have those slivers healed on
// load: a gap in what was watched no wider than HEAL_VIDEO seconds of video, between two watched stretches, is filled, and its paint taken from the stretch
// before it (the color that was painting when it played). It stays below SEEK_STEP, so an arrow-key skip is never filled.
const HEAL_VIDEO = 2.5
const HEAL_SAVED_BEFORE = Date.UTC(2026, 11, 22, 6) / 1000
// WebKit (Safari) can stop presenting pictures while the video plays on: currentTime, the clock and the marker keep moving, the picture freezes. Reproduced in
// Playwright WebKit on a real Lapse recording: setting currentTime to the time it already has (or within the same frame) during playback does it, at 1x to 8x, about
// two times in three, and only a seek to another frame ends it (pause and play, or another speed, do not). Where requestVideoFrameCallback exists (Safari 15.4+,
// Chrome) the marker and the counting follow the last picture really presented, not currentTime, and a stretch with no presented picture is neither watched nor
// painted. No new picture for STALL_MS of wall time while it plays (and has data) is a freeze; every RECOVER_MS of it the video is seeked to another frame:
// back to just before the last picture shown (so nothing is missed), then half a second ahead, and so on.
const STALL_MS = 1200
const RECOVER_MS = 2500
const REWIND = 0.25 // seconds of video before the last presented picture that a recovery seeks to: more than one frame of any recording
// A seek while playing to within this of the playhead is the same-frame seek that freezes WebKit's picture, and is no move the eye could see: it is not made.
const MIN_SEEK = 0.25

// The recording whose keys are live: the last one played or clicked.
let active = null
// The speed picked last: the next recording opens at it, so a reviewer who watches at 4x does not pick it again.
let speed = 1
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

// Paints every stretch from 0 to `end` that nothing covers yet (no paint, no AFK) as `kind`, and leaves every painted stretch as it is (Armand, 2026-12-21:
// "it should fill in the gaps, not overwrite everything"). Returns the new segments, or null when there was no hole.
export const fillHoles = (segments, afk, end, kind) => {
  let cursor = 0, out = segments, filled = false
  const holes = []
  union([...segments.map(([a, b]) => [a, b]), ...afk]).forEach(([a, b]) => {
    if (a >= end) return
    if (a - cursor > 0.01) holes.push([cursor, a])
    cursor = Math.max(cursor, b)
  })
  if (end - cursor > 0.01) holes.push([cursor, end])
  holes.forEach(([a, b]) => { out = paintRange(out, a, b, kind); filled = true })
  return filled ? out : null
}

// Fills the old tick slivers (see HEAL_VIDEO): returns { seen, segments, healed }. maxGap is in real seconds. A gap is only filled where what was watched
// and what was painted (with AFK) both stop: the mark of the lost stretch. A stretch painted nothing on purpose (0) while watched is left as it is.
export const heal = (seen, segments, afk, length, maxGap) => {
  const watched = union(seen)
  const painted = union([...segments.map(([a, b]) => [a, b]), ...afk])
  const gaps = []
  watched.forEach(([, b], index) => {
    const next = index + 1 < watched.length ? watched[index + 1][0] : length
    if (next > b && next - b <= maxGap) gaps.push([b, next])
  })
  let outSeen = watched, outSegments = segments.map((seg) => [...seg]), healed = false
  gaps.forEach(([a, b]) => {
    const paintedInside = painted.some(([x, y]) => x < b && y > a)
    if (paintedInside) return
    outSeen = union([...outSeen, [a, b]])
    const before = outSegments.find(([x, y]) => Math.abs(y - a) < 0.01)
    const after = outSegments.find(([x]) => Math.abs(x - b) < 0.01)
    const kind = (before || after)?.[2]
    if (kind) outSegments = paintRange(outSegments, a, b, kind)
    healed = true
  })
  return { seen: outSeen, segments: outSegments, healed }
}

export default class extends Controller {
  static values = { key: String, url: String, afkUrl: String, length: Number, playback: String, segments: Array, seen: Array, afk: Array, afkKnown: Boolean, savedAt: Number }

  connect() {
    this.segments = this.segmentsValue.map((seg) => [...seg])
    this.seen = this.seenValue.map((range) => [...range])
    this.afk = this.afkKnownValue ? this.afkValue.map((range) => [...range]) : []
    this.afkKnown = this.afkKnownValue
    this.afkState = this.afkKnown ? "done" : (this.afkUrlValue ? "checking" : "off")
    this.paint = null
    this.lastT = null
    this.playedTo = null
    this.shown = null // real seconds of the last picture the video presented (requestVideoFrameCallback); null until one arrives after a play or a seek
    this.shownAt = null
    this.playStartedAt = null
    this.stalled = false
    this.build()
    this.draw()
    this.onKey = (event) => this.key(event)
    document.addEventListener("keydown", this.onKey)
    this.onFullscreen = () => this.syncFull()
    ;["fullscreenchange", "webkitfullscreenchange"].forEach((name) => document.addEventListener(name, this.onFullscreen))
    if (!this.afkKnown && this.afkUrlValue && this.playbackValue) this.detectAfk()
    else if (!this.afkKnown) { this.afkState = "off"; this.draw() }
    this.announce()
  }

  disconnect() {
    document.removeEventListener("keydown", this.onKey)
    ;["fullscreenchange", "webkitfullscreenchange"].forEach((name) => document.removeEventListener(name, this.onFullscreen))
    if (this.expanded) this.setOverlay(false)
    clearTimeout(this.timer)
    if (this.frameId && this.video && this.video.cancelVideoFrameCallback) this.video.cancelVideoFrameCallback(this.frameId)
    this.frameId = null
    if (active === this) active = null
  }

  build() {
    this.video = null
    // The player is the one box that goes fullscreen: video, paint bar, controls and legend together, so the paint bar and the keys stay in reach.
    this.player = document.createElement("div")
    this.player.className = "lapse-player"
    if (this.playbackValue) {
      this.video = document.createElement("video")
      this.video.controls = false
      this.video.playsInline = true
      this.video.preload = "metadata"
      this.video.src = this.playbackValue
      this.video.className = "lapse-item__video"
      this.video.defaultPlaybackRate = speed
      this.video.playbackRate = speed
      ;["play", "pointerdown", "focus"].forEach((name) => this.video.addEventListener(name, () => { active = this }))
      this.video.addEventListener("click", () => this.togglePlay())
      this.frames = typeof this.video.requestVideoFrameCallback === "function"
      this.video.addEventListener("play", () => { this.playStartedAt = performance.now(); this.remark(); this.drawPlay() })
      // Buffering is not a freeze and counts nothing: counting restarts at the next presented picture.
      this.video.addEventListener("waiting", () => { this.lastT = null })
      this.video.addEventListener("playing", () => { this.playStartedAt = performance.now() })
      this.video.addEventListener("timeupdate", () => this.tick())
      // Where continuous playing reached: kept through the pause that comes just before "ended", so the last tick's stretch to the end is counted.
      this.video.addEventListener("pause", () => { this.tick(); this.settleAtPause(); this.playedTo = this.lastT; this.lastT = null; this.drawPlay(); this.flush() })
      this.video.addEventListener("seeking", () => { this.lastT = null; this.playedTo = null; this.shown = null })
      this.video.addEventListener("seeked", () => { if (this.video.paused) this.lastT = null; else { this.playStartedAt = performance.now(); this.remark() } })
      this.video.addEventListener("ended", () => { this.drawPlay(); this.finish() })
      ;["loadedmetadata", "durationchange"].forEach((name) => this.video.addEventListener(name, () => this.drawTime()))
      this.video.addEventListener("loadedmetadata", () => this.healOld(), { once: true })
      this.player.appendChild(this.video)
      this.watchFrames()
    }
    this.bar = document.createElement("div")
    this.bar.className = "lapse-paint__bar"
    this.bar.addEventListener("pointerdown", (event) => this.dragStart(event))
    this.bar.addEventListener("pointermove", (event) => { if (this.dragging) this.seek(event) })
    ;["pointerup", "pointercancel"].forEach((name) => this.bar.addEventListener(name, () => { this.dragging = false }))
    this.layer = document.createElement("div")
    this.layer.className = "lapse-paint__segs"
    this.head = document.createElement("span")
    this.head.className = "lapse-paint__head"
    this.bar.append(this.layer, this.head)
    this.legend = document.createElement("div")
    this.legend.className = "lapse-paint__legend"
    // The chips switch too, the same as their keys (the stop chip as 0).
    this.legend.addEventListener("click", (event) => {
      const chip = event.target instanceof Element && event.target.closest("[data-paint]")
      if (chip) this.setPaint(chip.dataset.paint === "none" ? null : chip.dataset.paint)
    })
    this.player.append(this.bar)
    if (this.video) this.player.append(this.buildControls())
    this.player.append(this.legend)
    // The state of the recording is the site's status badge (success once done, warning while unwatched, muted between); the AFK line is the field hint.
    this.status = document.createElement("span")
    this.status.className = "badge lapse-paint__status"
    this.status.dataset.size = "sm"
    this.status.setAttribute("aria-live", "polite")
    this.note = document.createElement("p")
    this.note.className = "field__hint"
    this.element.append(this.player, this.status, this.note)
    if (!this.video) {
      const button = document.createElement("button")
      button.type = "button"
      button.className = "btn lapse-paint__watched"
      button.dataset.variant = "cream"
      button.dataset.size = "sm"
      button.textContent = "I watched all of it on Lapse"
      button.addEventListener("click", () => { this.seen = [[0, this.lengthValue]]; this.changed() })
      this.element.append(button)
    }
    this.element.addEventListener("pointerdown", () => { active = this })
    this.drawPlay()
    this.drawTime()
    this.drawFull()
  }

  // The control row under the paint bar: play or pause, the time, the speed, fullscreen. The site's flat .btn buttons.
  buildControls() {
    const button = (label) => {
      const node = document.createElement("button")
      node.type = "button"
      node.className = "btn lapse-player__btn"
      node.dataset.variant = "cream"
      node.dataset.size = "icon"
      node.setAttribute("aria-label", label)
      node.dataset.iconBox = "" // the icon is centered in the button (the verify skill's icon check reads this)
      return node
    }
    const row = document.createElement("div")
    row.className = "lapse-player__controls"
    this.playButton = button("Play")
    this.playButton.addEventListener("click", () => this.togglePlay())
    this.time = document.createElement("span")
    this.time.className = "lapse-player__time"
    // The speed is the site's select (select.select inside a field), the same part the rest of the review page uses.
    const group = document.createElement("div")
    group.className = "field lapse-player__speed"
    const label = document.createElement("label")
    label.className = "label visually-hidden"
    label.textContent = "Playback speed"
    this.speedSelect = document.createElement("select")
    this.speedSelect.className = "select"
    this.speedSelect.id = `lapse-speed-${this.keyValue}`
    label.htmlFor = this.speedSelect.id
    SPEEDS.forEach((rate) => {
      const option = document.createElement("option")
      option.value = String(rate)
      option.textContent = `${rate}x`
      this.speedSelect.appendChild(option)
    })
    this.speedSelect.addEventListener("change", () => this.setSpeed(Number(this.speedSelect.value)))
    group.append(label, this.speedSelect)
    this.fullButton = button("Fullscreen")
    this.fullButton.addEventListener("click", () => { active = this; this.toggleFullscreen() })
    row.append(this.playButton, this.time, group, this.fullButton)
    this.drawSpeed()
    return row
  }

  drawPlay() {
    if (!this.playButton) return
    const playing = this.video && !this.video.paused && !this.video.ended
    this.playButton.innerHTML = playing ? ICONS.pause : ICONS.play
    this.playButton.setAttribute("aria-label", playing ? "Pause" : "Play")
  }

  drawTime() {
    if (!this.time || !this.video) return
    const total = Number.isFinite(this.video.duration) ? this.video.duration : 0
    this.time.textContent = `${clock(this.video.currentTime)} / ${clock(total)}`
  }

  drawSpeed() {
    if (!this.speedSelect) return
    this.speedSelect.value = String(this.video.playbackRate)
  }

  drawFull() {
    if (!this.fullButton) return
    const full = this.isFull()
    this.fullButton.innerHTML = full ? ICONS.shrink : ICONS.expand
    this.fullButton.setAttribute("aria-label", full ? "Exit fullscreen" : "Fullscreen")
    this.player.classList.toggle("is-full", this.fullElement() === this.player)
  }

  togglePlay() {
    if (!this.video) return
    active = this
    if (this.video.paused || this.video.ended) {
      const started = this.video.play()
      if (started && started.catch) started.catch(() => {})
    } else this.video.pause()
  }

  // Any speed counts the same: what was watched is worked out from where the playhead really moved, not from how long it played.
  setSpeed(rate) {
    if (!this.video) return
    // What played at the old speed is counted first, at the old speed's limit.
    if (!this.video.paused) this.tick()
    speed = rate
    this.video.defaultPlaybackRate = rate
    this.video.playbackRate = rate
    // The clock under the playhead restarts so the change itself is never counted as a jump.
    if (!this.video.paused) this.remark()
    this.drawSpeed()
  }

  seekBy(seconds) {
    if (!this.video || !(this.video.duration > 0)) return
    this.seekTo(Math.min(Math.max(this.video.currentTime + seconds, 0), this.video.duration))
  }

  // Every seek the viewer makes goes here. While it plays, a seek to the frame it is already on (a click on the playhead, a drag by a pixel, an arrow key stopped
  // by either end) is left out: WebKit answers it by freezing the picture while the clock runs on.
  seekTo(time) {
    if (!this.video.paused && Math.abs(time - this.video.currentTime) < MIN_SEEK) return
    this.video.currentTime = time
  }

  fullElement() { return document.fullscreenElement || document.webkitFullscreenElement || null }

  isFull() { return this.fullElement() === this.player || this.expanded === true }

  toggleFullscreen() {
    if (!this.video) return
    if (this.expanded) { this.setOverlay(false); return }
    if (this.fullElement() === this.player) {
      const leave = document.exitFullscreen || document.webkitExitFullscreen
      if (leave) leave.call(document)
      return
    }
    const enter = this.player.requestFullscreen || this.player.webkitRequestFullscreen
    // No element fullscreen (an iPhone): the same player fills the viewport instead.
    if (!enter) { this.setOverlay(true); return }
    try {
      const asked = enter.call(this.player)
      if (asked && asked.catch) asked.catch(() => this.setOverlay(true))
      // WebKit's prefixed call returns nothing: if it did not take, fall back.
      setTimeout(() => { if (this.fullElement() !== this.player && !this.expanded) this.setOverlay(true) }, 600)
    } catch (error) {
      this.setOverlay(true)
    }
  }

  setOverlay(on) {
    this.expanded = on
    this.player.classList.toggle("is-expanded", on)
    document.documentElement.classList.toggle("lapse-overlay-open", on)
    this.drawFull()
  }

  syncFull() { this.drawFull() }

  // Real seconds of recording per second of video.
  ratio() { return this.video && this.video.duration > 0 ? this.lengthValue / this.video.duration : 1 }

  // Heals the slivers the old counting left (HEAL_VIDEO), once the video's length is known, on recordings saved before the fix, and saves the result.
  healOld() {
    if (!this.video || !(this.video.duration > 0) || !this.savedAtValue || this.savedAtValue >= HEAL_SAVED_BEFORE || this.seen.length === 0) return
    const result = heal(this.seen, this.segments, this.afk, this.lengthValue, HEAL_VIDEO * this.ratio())
    if (!result.healed) return
    this.seen = result.seen
    this.segments = result.segments
    this.draw()
    this.announce()
    this.flush()
  }

  // Starts counting from the playhead: the clock and the real time are kept together, so a speed is never mistaken for a skip.
  mark(t) {
    this.lastT = t
    this.lastAt = performance.now()
  }

  // Marks where the picture really is: the last presented one, or currentTime where the browser cannot say. While playing with no picture presented yet (just
  // after a play or a seek) there is nothing to mark: the first presented picture marks.
  remark() {
    const t = this.position()
    if (t !== null) this.mark(t)
  }

  playing() { return Boolean(this.video) && !this.video.paused && !this.video.ended }

  // Real seconds into the recording of what the viewer is shown: the last presented picture while it plays (null before the first one), else the playhead.
  position() {
    if (this.frames && this.playing()) return this.shown
    return this.now()
  }

  // Follows the pictures the video really presents. Each one moves the marker and, after a freeze, restarts the counting where the picture is.
  watchFrames() {
    if (!this.frames) return
    const onFrame = (_time, metadata) => {
      this.frameId = this.video.requestVideoFrameCallback(onFrame)
      if (!(this.video.duration > 0)) return
      this.shown = (metadata.mediaTime / this.video.duration) * this.lengthValue
      this.shownAt = performance.now()
      this.shownMedia = metadata.mediaTime
      this.stalled = false
      if (this.playing()) {
        this.head.style.left = `${(this.shown / this.lengthValue) * 100}%`
        if (this.lastT === null) this.mark(this.shown)
      }
    }
    this.frameId = this.video.requestVideoFrameCallback(onFrame)
  }

  // True while the video plays but presents no pictures (see STALL_MS). Starts the recovery, and goes on up its steps for as long as the freeze lasts.
  frozen() {
    if (!this.frames || !this.playing()) { this.stalled = false; return false }
    // Buffering shows as a lack of data: that is the network, not a freeze, and nothing is counted while it lasts anyway.
    if (this.video.readyState < 3) return false
    const now = performance.now()
    if (!this.stalled) {
      if (now - Math.max(this.shownAt || 0, this.playStartedAt || 0) <= STALL_MS) return false
      this.stalled = true
      this.stalledAt = now
      this.recovery = 0
    }
    this.lastT = null // what runs by while frozen is not watched and not painted
    const age = now - this.stalledAt
    if (document.hidden) return true
    // Another frame: the same-time seek that caused the freeze would only repeat it. Back before the last picture first, then ahead of the playhead.
    if (this.recovery === 0 || age > this.recovery * RECOVER_MS) {
      const back = this.recovery % 2 === 0
      const target = back ? (this.shownMedia ?? this.video.currentTime) - REWIND : this.video.currentTime + 0.5
      this.recovery += 1
      this.video.currentTime = Math.min(Math.max(target, 0), this.video.duration)
    }
    return true
  }

  // Real seconds into the recording at the playhead.
  now() {
    const video = this.video
    return video && video.duration > 0 ? (video.currentTime / video.duration) * this.lengthValue : 0
  }

  tick() {
    // The marker and the counting follow what is shown: the last presented picture while it plays, so a frozen picture never lets them run ahead.
    const t = this.video && !this.video.paused && this.frames ? this.shown : this.now()
    if (t !== null) this.head.style.left = `${(t / this.lengthValue) * 100}%`
    this.drawTime()
    if (!this.video || (this.video.paused && !this.video.ended)) return
    if (this.frozen() || t === null) return
    const last = this.lastT
    // Playing but not yet counting (it just started or was skipped to): count from here.
    if (last === null) { this.mark(t); return }
    if (t <= last) { this.mark(t); return }
    // A jump bigger than the playhead can move at this speed in the time that passed is a skip, not playing: not watched, not painted.
    const ratio = this.ratio()
    const elapsed = (performance.now() - (this.lastAt || performance.now())) / 1000
    if (t - last > (this.video.playbackRate * elapsed * 2 + 1) * ratio) { this.mark(t); return }
    this.cover(last, t)
    this.mark(t)
  }

  // On pause tick() has nothing to count (the video is already paused), so the stretch played since the last timeupdate is counted here, under the same skip
  // limit as tick(): without it that stretch was never watched or painted, and playing on from the pause point left a sliver.
  settleAtPause() {
    const last = this.lastT
    if (!this.video || last === null) return
    const t = this.now()
    if (t <= last) return
    const elapsed = (performance.now() - (this.lastAt || performance.now())) / 1000
    if (t - last > (this.video.playbackRate * elapsed * 2 + 1) * this.ratio()) return
    this.cover(last, t)
    this.mark(t)
  }

  // Played to the end: the stretch from the last tick to the end counts, but only when playing reached within a tick or so of it (a skip to the end does not).
  finish() {
    const from = this.lastT !== null ? this.lastT : this.playedTo
    const tick = (this.video ? this.video.playbackRate : 1) * this.ratio() // about a second of wall time at this speed
    if (from !== null && from !== undefined && this.lengthValue - from <= tick * 2 + GAP) this.cover(from, this.lengthValue)
    this.lastT = null
    this.playedTo = null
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
    // The speed select lets the paint keys through (pick a speed, then press 1, 2 or 3); Space, F and the arrows stay its own.
    const ownSelect = target === this.speedSelect
    if (target instanceof HTMLElement && !ownSelect && (target.closest("input, textarea, select, [contenteditable='true']"))) return
    if (event.key === "Escape") {
      if (this.expanded) { this.setOverlay(false); event.preventDefault() }
      return
    }
    const name = event.key.toLowerCase()
    if (this.video && !ownSelect && (name === " " || name === "f" || name === "arrowleft" || name === "arrowright")) {
      // A button elsewhere on the page (Approve, say) keeps its own Space.
      const control = target instanceof HTMLElement && target.closest("button, a, summary, [role='button']")
      if (control && !this.element.contains(control)) return
      event.preventDefault()
      // A focused player button would click on Space's key-up: swallow that, the keys already did the work.
      if (name === " " && control) window.addEventListener("keyup", (up) => { if (up.key === " ") up.preventDefault() }, { once: true, capture: true })
      if (event.repeat && (name === " " || name === "f")) return
      if (name === " ") this.togglePlay()
      else if (name === "f") this.toggleFullscreen()
      else this.seekBy(name === "arrowleft" ? -SEEK_STEP : SEEK_STEP)
      return
    }
    if (event.key !== "0" && !KEYS[event.key]) return
    event.preventDefault()
    this.setPaint(event.key === "0" ? null : KEYS[event.key])
  }

  // Every way of switching (the keys 1, 2, 3, 0 and the legend's chips) comes here. What played since the last tick is painted the old color first, so the
  // new color starts exactly where the old one ended: no gap between them, playing or paused, at any speed.
  // Picking a color also paints every stretch not painted yet from the start up to the playhead in it, at once, playing, paused or skipped to (Armand,
  // 2026-12-21: skip to the end and press 1 and all of it not painted yet is art). Painting is not watching: what was watched still only grows as it plays.
  setPaint(kind) {
    active = this
    if (this.video && !this.video.paused) this.tick()
    this.paint = kind
    if (kind) {
      const playing = this.video && !this.video.paused
      const upTo = !this.video ? this.lengthValue : playing ? (this.lastT ?? this.position() ?? this.now()) : this.now()
      const filled = fillHoles(this.segments, this.afk, Math.min(upTo, this.lengthValue), kind)
      if (filled) { this.segments = filled; this.changed(); return }
    }
    this.draw()
  }

  dragStart(event) {
    this.dragging = true
    if (this.bar.setPointerCapture) { try { this.bar.setPointerCapture(event.pointerId) } catch (error) { /* a synthetic pointer: no capture */ } }
    this.seek(event)
  }

  seek(event) {
    if (!this.video || !(this.video.duration > 0)) return
    const rect = this.bar.getBoundingClientRect()
    this.seekTo(Math.min(Math.max((event.clientX - rect.left) / rect.width, 0), 1) * this.video.duration)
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
    // The keys are Basecoat kbd; each kind is a badge with a swatch of its color on the bar (plain at rest, the dark info badge while it is the one painting).
    const keys = Object.entries(KEYS).map(([key, kind]) => `<button type="button" class="lapse-paint__chip" data-paint="${kind}" aria-pressed="${this.paint === kind}"><kbd class="kbd">${key}</kbd> <span class="badge" data-variant="${this.paint === kind ? "info" : "plain"}"><i class="lapse-paint__swatch lapse-paint__swatch--${kind}"></i>${LABELS[kind]}</span></button>`)
    this.legend.innerHTML = `${keys.join(" ")} <button type="button" class="lapse-paint__chip" data-paint="none" aria-pressed="${this.paint === null}"><kbd class="kbd">0</kbd> Stop</button> <span class="field__hint lapse-paint__now">${this.paint ? `Painting ${LABELS[this.paint].toLowerCase()} as it plays` : "Not painting: press 1, 2 or 3 while it plays"}</span>`
    const watched = covered(this.seen), painted = covered([...this.segments.map(([a, b]) => [a, b]), ...this.afk])
    // Watching and painting are separate: say which of the two is still left.
    const watchedAll = !hasGap(this.seen, this.lengthValue), paintedAll = !hasGap([...this.segments.map(([a, b]) => [a, b]), ...this.afk], this.lengthValue)
    const left = !watchedAll && !paintedAll ? "Watch to the end and paint every stretch." : !watchedAll ? "Watch it to the end." : "Paint every stretch."
    this.status.textContent = this.isComplete() ? "Watched and painted: done." : watched < 1 && painted < 1 ? "Not watched yet." : `Watched ${watchedAll ? 100 : Math.min(this.pct(watched), 99)}%, painted ${paintedAll ? 100 : Math.min(this.pct(painted), 99)}%. ${left}`
    this.status.dataset.state = this.isComplete() ? "done" : watched < 1 ? "unwatched" : "partial"
    this.status.dataset.variant = { done: "success", unwatched: "warning", partial: "muted" }[this.status.dataset.state]
    const afkTotal = covered(this.afk)
    this.note.textContent = { checking: "Checking for idle (AFK) stretches...", off: "AFK check failed for this recording: paint idle stretches as ineligible yourself.", done: afkTotal > 0 ? `AFK detection marked ${Math.round(afkTotal / 60)} min as ineligible (hatched). Paint over it if it was real work.` : "No AFK spans." }[this.afkState]
  }

  detectAfk() {
    afkQueue = afkQueue.then(() => this.runAfk())
  }

  async runAfk() {
    try {
      // The server checks in the background: it answers `pending` until the result is stored, so ask again every few seconds (up to 6 minutes).
      let response, answer
      for (let attempt = 0; attempt < 120; attempt++) {
        response = await fetch(this.afkUrlValue, { method: "POST", headers: { "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content || "", Accept: "application/json", "Content-Type": "application/json" }, body: JSON.stringify({ timelapse_id: this.keyValue, length_seconds: Math.round(this.lengthValue) }) })
        answer = await response.json()
        if (!response.ok || !answer.pending) break
        await new Promise((resolve) => setTimeout(resolve, 3000))
      }
      if (answer.pending) answer = { available: false }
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
