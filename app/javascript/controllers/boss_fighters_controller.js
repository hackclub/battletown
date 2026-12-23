import { Controller } from "@hotwired/stimulus"

// Keeps the boss stage on the dashboard live (app/views/dashboard/_stage.html.erb). Every 30 seconds, while the tab is visible, it asks
// GET /boss/fighters (Bosses::Presenter#live_payload) and redraws from the answer. A payload from a server of another version, or from a page
// open before a deploy, may miss any key: every read below checks its type first and draws only what is there, so nothing throws:
//
// - the FIGHTERS: one circle per person who coded in the last 24 hours (at most 12), found again by their key. A new one pops in, one
//   that left shrinks away, and a changed one just gets other classes (its size and its hit), so the CSS transitions glide it there.
//   A circle keeps the place (stage__fan--pN) it first got, so nobody jumps around when somebody else comes or goes.
//   Each circle also has its own rhythm (start offset, speed, bob, lunge): the payload's `motion` steps become classes (stage__fan--da3,
//   see Bosses::FighterMotion and dashboard.css; the CSP has no style attributes). They are put on once, when the circle is built, and a
//   redraw never touches them, so a circle that stays keeps its animation running and nobody falls back into step.
// - the boss's health bar, its two plates, the visually hidden summary (health and HP) and arena sentence
//   (which says so in words when nobody coded; nothing about an empty arena is drawn on screen).
// - the lighter segment at the right end of the health left (Bosses::Preview): what everybody's unshipped hours would deal if shipped now. The
//   payload's `preview` is { percent, hp, would_defeat } or null (no segment); a payload without the key leaves it alone. Its place is two custom
//   properties set through the CSSOM (--left, --preview; the CSP has no style attributes), its sentence goes after the summary.
//
// - the viewer's own free-sticker bar under the gear (dashboard/_sticker_gate, Shop::StickerUnlock): the poll's `sticker` is { unlocked, minutes, target, text,
//   label } or null (claimed: the bar goes away); a payload without the key (a push, or an older server) leaves it alone. Once unlocked the bar is replaced by
//   the claim link, and a polite status line says so.
//
// It listens for a window event "boss:refresh" (the development event simulator sends it after every action) and refreshes at once.
// It pauses while the tab is hidden and refreshes the moment the tab is back; a failed or refused request backs the next one off
// (30 s, 1 min, 2 min ... at most 5 min); it stops for good when the answer is not the JSON (signed out) and when the page goes away
// (disconnect, or before Turbo caches the page). Requests are never closer than MIN_GAP_MS, which keeps well under the endpoint's
// limit of about 12 a minute however often "boss:refresh" fires.
//
// Live pushes (boss_live_controller.js, Bosses::Live) arrive as "boss-live:draw" with a payload shaped like the poll's, and are drawn the same way.
// While the socket is up ("boss-live:state" live) the poll only reconciles every LIVE_POLL_MS (a safety net for a message that never came);
// when it is down the poll is the 30-second one again, and a reconnect asks once at once.
//
// A payload about ANOTHER boss than the page shows (the boss fell and the next one spawned in the same moment, Bosses::Assign) swaps the stage to the new boss on
// the spot, whether it came by push or by the poll: the picture (same-origin address only), its alt text and size, the bar at full health with
// no hit flash, the crowd cleared at once (the new boss has its own circles and keys), the viewer's own sentence emptied, and then one request
// for the viewer's own circle key and sentence, which belong to the new boss.
//
// Everything from the server goes in with createElement, textContent and setAttribute, never as markup.
const POLL_MS = 30_000
const MIN_GAP_MS = 5_000
const LIVE_POLL_MS = 120_000 // the poll while the socket is healthy: a reconcile, not the main way the stage updates
const MAX_BACKOFF_MS = 300_000
const SLOTS = 12 // places around the boss (stage__fan--p1 to p12), the most circles the page draws
const LEAVE_MS = 400
const ENTER_MS = 500
const STATES = ["in-progress", "none"]
const MOTION_STEPS = { da: 8, db: 12, dc: 6, de: 10, ba: 4, la: 8, lb: 7 } // how many steps each has (Bosses::FighterMotion::STEPS)
const MANAGED_CLASS = /^stage__fan--(s\d|hit-\w+|you)$/

export default class extends Controller {
  static targets = ["crowd", "bar", "healthText", "summary", "plate", "name", "arena", "art", "ring", "bossLabel", "announce", "preview", "previewHit", "previewTip", "sticker", "stickerLocked", "stickerBar", "stickerText", "stickerClaim", "stickerNote", "eventLine", "eventTitle", "eventSub", "eventBar"]
  static values = { url: String, crewUrl: String, crewKeys: Array }

  connect() {
    this.stopped = false
    this.failures = 0
    this.lastAt = 0
    this.inFlight = false
    this.again = false
    this.onVisibility = () => (document.hidden ? this.clearTimers() : this.refresh())
    this.onRefresh = () => this.refresh()
    this.onKeydown = (event) => event.key === "Escape" && this.dismissCard()
    this.onPoint = (event) => this.showCards(event.target.closest?.(".stage__fan"))
    this.live = false
    this.onLiveDraw = (event) => this.draw(event.detail)
    this.onLiveState = (event) => this.liveState(event.detail)
    this.element.addEventListener("boss-live:draw", this.onLiveDraw)
    this.element.addEventListener("boss-live:state", this.onLiveState)
    document.addEventListener("visibilitychange", this.onVisibility)
    document.addEventListener("keydown", this.onKeydown)
    window.addEventListener("boss:refresh", this.onRefresh)
    if (this.hasCrowdTarget) ["pointerover", "focusin"].forEach((name) => this.crowdTarget.addEventListener(name, this.onPoint))
    this.drawPreview(this.previewFromPage())
    this.syncDepth()
    this.startAiming()
    this.schedule()
  }

  // Every arrow flies from its person to the boss's body and ends on contact: the direction (--tx, --ty, a unit vector) and the distance (--gap, from the
  // circle's edge to where the arrow lands, in px) are measured from the real boxes whenever the crowd, the picture or the window changes, and set through the
  // CSSOM (the CSP has no style attributes). Before this runs, or without a picture, the stylesheet's fixed fallback applies.
  startAiming() {
    if (!this.hasCrowdTarget) return
    if (!this.hasArtTarget) { this.crowdTarget.dataset.placed = ""; return } // no picture, nothing to place against: show the crowd as the stylesheet has it
    this.aimNow = () => { this.aimFrame = null; this.aim() }
    this.scheduleAim = () => { this.aimFrame ||= requestAnimationFrame(this.aimNow) }
    this.resizeObserver = new ResizeObserver(this.scheduleAim)
    this.resizeObserver.observe(this.artTarget)
    if (this.hasRingTarget) this.resizeObserver.observe(this.ringTarget)
    this.mutationObserver = new MutationObserver(this.scheduleAim)
    this.mutationObserver.observe(this.crowdTarget, { childList: true, subtree: true, attributes: true, attributeFilter: ["class"] })
    this.crowdTarget.addEventListener("transitionend", this.scheduleAim) // circles glide to a new size, so measure again when they arrive
    this.artTarget.addEventListener("load", this.scheduleAim)
    window.addEventListener("resize", this.scheduleAim)
    this.keepInView() // at once, before the first paint: the places need the crowd's and the ring's boxes only, never the boss's picture, so nothing waits for it to load
    this.scheduleAim()
  }

  stopAiming() {
    this.resizeObserver?.disconnect()
    this.mutationObserver?.disconnect()
    cancelAnimationFrame(this.aimFrame)
    this.crowdTarget?.removeEventListener("transitionend", this.scheduleAim)
    this.artTarget?.removeEventListener("load", this.scheduleAim)
    window.removeEventListener("resize", this.scheduleAim)
  }

  // The boss's painted body, found once per picture: a small copy of its alpha channel (cells that are mostly opaque) and the middle of those cells. Null when
  // the picture is not loaded yet or the browser will not let the page read it; aim() then falls back to a box in the picture's middle.
  bodyMask() {
    const img = this.artTarget
    if (!img.complete || !img.naturalWidth) return null
    const key = img.currentSrc || img.src
    if (this.mask && this.mask.key === key) return this.mask
    const width = 96
    const height = Math.max(1, Math.round(width * img.naturalHeight / img.naturalWidth))
    let data
    try {
      const canvas = document.createElement("canvas")
      canvas.width = width
      canvas.height = height
      const context = canvas.getContext("2d", { willReadFrequently: true })
      context.drawImage(img, 0, 0, width, height)
      data = context.getImageData(0, 0, width, height).data
    } catch (error) {
      return (this.mask = { key, cells: null })
    }
    const cells = new Uint8Array(width * height)
    let sx = 0, sy = 0, n = 0
    for (let i = 0; i < cells.length; i++) {
      if (data[i * 4 + 3] > 128) { cells[i] = 1; sx += i % width; sy += Math.floor(i / width); n++ }
    }
    if (!n) return (this.mask = { key, cells: null })
    // The inside of the body: cells whose eight neighbors are body too, so a tip aimed at one is on paint and not on an outline or a thin spike. A figure
    // too thin for any falls back to all of its cells.
    const inner = new Uint8Array(cells.length)
    let m = 0
    for (let y = 1; y < height - 1; y++) {
      for (let x = 1; x < width - 1; x++) {
        const i = y * width + x
        if (cells[i] && cells[i - 1] && cells[i + 1] && cells[i - width] && cells[i + width] && cells[i - width - 1] && cells[i - width + 1] && cells[i + width - 1] && cells[i + width + 1]) { inner[i] = 1; m++ }
      }
    }
    return (this.mask = { key, cells: m ? inner : cells, width, height, cx: sx / n, cy: sy / n })
  }

  // The point on the painted body an arrow should land on, as {x, y} in the page: the nearest cell of the body to the circle, pulled a third of the way
  // toward the body's middle so the arrow's tip is inside the figure and not on its outline. An arrow cannot be shorter than minReach (from the circle's
  // middle to its tip), so a circle that sits over the body aims at the nearest cell at least that far away; a nearer one would be overshot onto empty space.
  bodyTarget(mask, art, cx, cy, minReach = 0) {
    const scale = Math.min(art.width / mask.width, art.height / mask.height) // the picture is drawn with object-fit: contain
    const ox = art.left + (art.width - mask.width * scale) / 2
    const oy = art.top + (art.height - mask.height * scale) / 2
    const mx = (cx - ox) / scale
    const my = (cy - oy) / scale
    const minimum = (minReach / scale) ** 2
    let best = -1, bestDistance = Infinity, nearest = -1, nearestDistance = Infinity
    for (let i = 0; i < mask.cells.length; i++) {
      if (!mask.cells[i]) continue
      const d = (i % mask.width + 0.5 - mx) ** 2 + (Math.floor(i / mask.width) + 0.5 - my) ** 2
      if (d < nearestDistance) { nearestDistance = d; nearest = i }
      if (d >= minimum && d < bestDistance) { bestDistance = d; best = i }
    }
    if (best < 0) best = nearest // the whole body is nearer than the arrow is long
    let tx = best % mask.width + 0.5
    let ty = Math.floor(best / mask.width) + 0.5
    const px = tx + (mask.cx - tx) * 0.33
    const py = ty + (mask.cy - ty) * 0.33
    if (mask.cells[Math.floor(py) * mask.width + Math.floor(px)] && (px - mx) ** 2 + (py - my) ** 2 >= minimum) { tx = px; ty = py }
    return { x: ox + tx * scale, y: oy + ty * scale }
  }

  // Nobody stands past the sides of the window, under the quest card, on the boss or on each other: each circle's own place (the stylesheet's --x, --y,
  // --nx, --ny) is measured with the glide off and, where it collides, nudged through --sx and --sy (px), which the circle's position adds. A few passes
  // of pushing apart settle even a full crowd on a phone. Whoever is least disturbed is moved least: each pair shares the push.
  // Two rules keep the crowd looking the same on both sides of the boss (Armand, 2026-12-17: "positioned in a similar way on the left as to the right"):
  //  - A place is measured where the layout puts it (offsetLeft, offsetTop), never where the idle bob has lifted it at this instant, so the nudges do not depend
  //    on the animation's phase and a circle does not jump when a poll redraws.
  //  - Places come in pairs (p1 and p2, p3 and p4 ... c1 and c2, c3 and c4: odd on the left, even on the right). Whatever moves one of a pair moves the other the same
  //    way: both take the smaller distance from the boss's middle and the lower of the two heights. The quest card, which only the right side ever meets, therefore
  //    costs both sides the same room. Nobody stands on the band under the arena: that edge is the last word, even for your own circle in front of the boss's feet.
  keepInView() {
    const fans = [...this.crowdTarget.querySelectorAll(".stage__fan:not(.stage__fan--leaving)")]
    if (!fans.length) { this.crowdTarget.dataset.placed = ""; return }
    this.placePlus(fans)
    fans.forEach((fan) => { fan.style.setProperty("transition", "none"); fan.style.setProperty("--sx", "0px"); fan.style.setProperty("--sy", "0px") })
    const gap = 8
    const cardGap = 12
    const width = document.documentElement.clientWidth
    const crowd = this.crowdTarget.getBoundingClientRect()
    const rest = (fan) => ({ x: crowd.left + fan.offsetLeft + fan.offsetWidth / 2, y: crowd.top + fan.offsetTop + fan.offsetHeight / 2, r: fan.offsetWidth / 2 })
    const circles = fans.map(rest)
    const base = circles.map((circle) => ({ x: circle.x, y: circle.y }))
    const boxes = (selectors) => selectors.map((selector) => document.querySelector(selector)).filter((el) => el?.offsetParent).map((el) => el.getBoundingClientRect()).filter((box) => box.width)
    const cards = boxes([".stage__quest-rows", ".stage__quests-open", ".stage__gear"])
    // The v2 stage has more to keep clear of: the day strip and the streak chip stand above the arena (a circle that reaches them goes down), the ship bar and its button
    // (the parked Ship button too) and the band itself under it (a circle that reaches them goes up). Each only exists on the v2 stage.
    const above = boxes([".stage--v2 .stage__week", ".stage--v2 .stage__hud", ".stage--v2 .streak-chip"])
    const below = boxes([".stage--v2 .ship-bar", ".stage--v2 .stage__next .next-step__row", ".stage--v2 .stage__next"])
    const floor = Math.min(Infinity, ...below.map((box) => box.top))
    // The ground: the hill's top edge is where the arena's ::before starts. A circle's middle stands on it or below it, never up in the sky (a short window squeezes the arena).
    const arena = this.crowdTarget.closest(".stage__arena") || this.element
    const hillTop = parseFloat(getComputedStyle(arena, "::before").top)
    const ground = Number.isFinite(hillTop) ? arena.getBoundingClientRect().top + hillTop : -Infinity
    const boss = this.hasRingTarget ? this.ringTarget.getBoundingClientRect() : null
    const heart = boss && boss.width ? { x: boss.left + boss.width / 2, y: boss.top + boss.height / 2, r: Math.min(boss.width, boss.height) / 2 } : null
    const middle = boss && boss.width ? boss.left + boss.width / 2 : width / 2
    const places = fans.map((fan) => {
      const match = /\bstage__fan--(p|c)(\d+)\b/.exec(fan.className)
      return match ? { kind: match[1], n: Number(match[2]) } : { kind: "p", n: 0 }
    })
    const partner = new Map() // index of a circle -> index of its mirror image
    const byPlace = new Map(places.map((place, index) => [`${place.kind}${place.n}`, index]))
    places.forEach((place, index) => {
      if (place.n === 0) return
      const other = byPlace.get(`${place.kind}${place.n % 2 ? place.n + 1 : place.n - 1}`)
      if (other !== undefined) partner.set(index, other)
    })
    // Empty team places ("+") are not circles of the crowd but stand in it: fixed circles the others keep clear of.
    const fixed = [...this.element.querySelectorAll(".stage__slot")].filter((el) => el.offsetParent).map((el) => { const box = el.getBoundingClientRect(); return { x: box.left + box.width / 2, y: box.top + box.height / 2, r: box.width / 2 } })
    for (let pass = 0; pass < 300; pass++) {
      let moved = false
      for (let i = 0; i < circles.length; i++) {
        for (let j = i + 1; j < circles.length; j++) {
          const a = circles[i], b = circles[j]
          let dx = b.x - a.x, dy = b.y - a.y
          let distance = Math.hypot(dx, dy)
          const need = a.r + b.r + gap
          if (distance >= need) continue
          if (distance < 0.01) { dx = 1; dy = 0; distance = 1 }
          const push = (need - distance) / 2
          a.x -= (dx / distance) * push; a.y -= (dy / distance) * push
          b.x += (dx / distance) * push; b.y += (dy / distance) * push
          moved = true
        }
      }
      circles.forEach((circle, index) => {
        // A "+" is on one side by design, but the pairs are mirrored, so the circles that have a mirror partner keep clear of the "+" and of its reflection.
        const obstacles = partner.has(index) ? fixed.flatMap((slot) => [slot, { ...slot, x: 2 * middle - slot.x }]) : fixed
        obstacles.forEach((slot) => {
          const dx = circle.x - slot.x, dy = circle.y - slot.y
          const distance = Math.hypot(dx, dy) || 1
          const need = slot.r + circle.r + gap
          if (distance < need) { circle.x = slot.x + (dx / distance) * need; circle.y = slot.y + (dy / distance) * need; moved = true }
        })
        if (heart) {
          const dx = circle.x - heart.x, dy = circle.y - heart.y
          const distance = Math.hypot(dx, dy) || 1
          const need = heart.r + circle.r + gap
          if (distance < need) { circle.x = heart.x + (dx / distance) * need; circle.y = heart.y + (dy / distance) * need; moved = true }
        }
        // The quest card: a circle that reaches it goes down, clear of its foot, when the ground has room, else in toward the boss.
        cards.forEach((card) => {
          const hit = circle.x + circle.r > card.left - cardGap && circle.x - circle.r < card.right && circle.y + circle.r > card.top - cardGap && circle.y - circle.r < card.bottom + cardGap
          if (!hit) return
          const lower = card.bottom + cardGap + circle.r
          if (lower + circle.r + gap <= floor && circle.y - circle.r < card.bottom + cardGap) circle.y = lower
          else circle.x = Math.min(circle.x, card.left - cardGap - circle.r)
          moved = true
        })
        const meets = (box) => circle.x + circle.r > box.left - gap && circle.x - circle.r < box.right + gap && circle.y + circle.r > box.top - gap && circle.y - circle.r < box.bottom + gap
        above.forEach((box) => { if (meets(box)) { circle.y = box.bottom + gap + circle.r; moved = true } })
        below.forEach((box) => { if (meets(box)) { circle.y = box.top - gap - circle.r; moved = true } })
        if (circle.y < ground + 2) { circle.y = ground + 2; moved = true }
        const left = gap + circle.r, right = width - gap - circle.r
        if (circle.x < left) { circle.x = left; moved = true }
        if (circle.x > right) { circle.x = right; moved = true }
        if (places[index].kind === "p" && places[index].n === 0 && Math.abs(circle.x - middle) > 0.01) { circle.x = middle; moved = true } // you stand on the middle line, whatever pushes
      })
      // The mirror: each pair keeps the same distance from the boss's middle (the smaller) and the same height (the lower).
      partner.forEach((other, index) => {
        if (index > other) return
        const a = circles[index], b = circles[other]
        const left = a.x < b.x ? a : b, right = a.x < b.x ? b : a
        const distance = Math.min(middle - left.x, right.x - middle)
        const y = Math.max(a.y, b.y)
        if (Math.abs(left.x - (middle - distance)) + Math.abs(right.x - (middle + distance)) + Math.abs(a.y - y) + Math.abs(b.y - y) > 0.01) moved = true
        left.x = middle - distance; right.x = middle + distance; a.y = y; b.y = y
      })
      if (!moved) break
    }
    fans.forEach((fan, index) => {
      fan.style.setProperty("--sx", `${Math.round(circles[index].x - base[index].x)}px`)
      fan.style.setProperty("--sy", `${Math.round(circles[index].y - base[index].y)}px`)
    })
    void this.crowdTarget.offsetWidth
    fans.forEach((fan) => fan.style.removeProperty("transition"))
    this.crowdTarget.dataset.placed = ""
  }

  // The one "+" stands on the side that has fewer things (the same sum as TeamsHelper#crew_slot_place): the team places fill in order, the "+" skips to the right-hand place
  // when the left has more. Run on every placement, so a crowd that grows or shrinks moves it.
  placePlus(fans) {
    const item = this.element.querySelector(".stage__slot-item")
    if (!item) return
    const places = fans.map((fan) => /\bstage__fan--(p|c)(\d+)\b/.exec(fan.className)).filter(Boolean).map((m) => ({ kind: m[1], n: Number(m[2]) }))
    const crew = places.filter((place) => place.kind === "c").length
    const others = places.filter((place) => place.kind === "p" && place.n > 0).length
    const natural = crew + 1
    const sides = { left: Math.ceil(others / 2) + Math.ceil(crew / 2), right: Math.floor(others / 2) + Math.floor(crew / 2) }
    const place = natural % 2 === 1 && natural < 4 && sides.left > sides.right ? natural + 1 : natural
    const was = [...item.classList].find((name) => /^stage__fan--c\d+$/.test(name))
    if (was !== `stage__fan--c${place}`) { if (was) item.classList.remove(was); item.classList.add(`stage__fan--c${place}`) }
  }

  aim() {
    this.keepInView()
    const art = this.artTarget.getBoundingClientRect()
    if (!art.width || !art.height) return
    const mask = this.bodyMask()
    // Without a readable body the target is the middle part of the picture's box: the nearest point of the box pulled in from the sides and the top.
    const left = art.left + art.width * 0.12
    const right = art.right - art.width * 0.3
    const top = art.top + art.height * 0.3
    const bottom = art.bottom - art.height * 0.06
    this.crowdTarget.querySelectorAll(".stage__fan").forEach((fan) => {
      if (fan.classList.contains("stage__fan--leaving")) return
      const box = fan.getBoundingClientRect()
      if (!box.width) return
      const cx = box.left + box.width / 2
      const cy = box.top + box.height / 2
      const arrow = box.width * (fan.classList.contains("stage__fan--hit-ship") ? 1.1 : fan.classList.contains("stage__fan--hit-code") ? 0.8 : 0.9)
      let target
      if (mask?.cells) {
        target = this.bodyTarget(mask, art, cx, cy, box.width / 2 + arrow * 0.4)
      } else {
        target = { x: Math.min(Math.max(cx, left), right), y: Math.min(Math.max(cy, top), bottom) }
      }
      const dx = target.x - cx
      const dy = target.y - cy
      const distance = Math.hypot(dx, dy)
      if (distance < 1) return
      // The arrow's head is 0.4 of its size from its middle, so its middle stops that far short of the target and the head lands on it.
      const gap = Math.max(distance - box.width / 2 - arrow * 0.4, 0)
      fan.style.setProperty("--tx", (dx / distance).toFixed(3))
      fan.style.setProperty("--ty", (dy / distance).toFixed(3))
      fan.style.setProperty("--gap", `${gap.toFixed(1)}px`)
    })
  }

  disconnect() {
    this.stop()
  }

  // Stop for good: no timers, no request in flight, no listeners, and no half-way animation left in the page Turbo is about to cache.
  stop() {
    this.stopped = true
    this.clearTimers()
    this.abort?.abort()
    document.removeEventListener("visibilitychange", this.onVisibility)
    document.removeEventListener("keydown", this.onKeydown)
    window.removeEventListener("boss:refresh", this.onRefresh)
    if (this.hasCrowdTarget) ["pointerover", "focusin"].forEach((name) => this.crowdTarget.removeEventListener(name, this.onPoint))
    this.element.removeEventListener("boss-live:draw", this.onLiveDraw)
    this.element.removeEventListener("boss-live:state", this.onLiveState)
    clearTimeout(this.hitTimer)
    this.stopAiming()
    if (this.hasBarTarget) this.barTarget.classList.remove("stage__bar--hit")
    if (this.hasCrowdTarget) {
      this.crowdTarget.querySelectorAll(".stage__fan--leaving").forEach((element) => element.remove())
      this.crowdTarget.querySelectorAll(".stage__fan--entering").forEach((element) => element.classList.remove("stage__fan--entering"))
    }
  }

  // Escape puts the open card away (it can cover other circles) until the pointer or focus reaches another circle (WCAG 1.4.13).
  dismissCard() {
    this.dismissPreviewTip()
    if (!this.hasCrowdTarget) return
    this.dismissedFan = this.crowdTarget.querySelector(".stage__fan:hover") || document.activeElement?.closest?.(".stage__fan")
    if (this.dismissedFan) this.crowdTarget.dataset.tipsHidden = ""
  }

  // The same for the striped segment's card: Escape puts it away until the pointer or focus leaves the segment and comes back.
  dismissPreviewTip() {
    if (!this.hasPreviewHitTarget) return
    const lane = this.previewHitTarget
    if (!lane.matches(":hover, :focus-within")) return
    lane.dataset.tipDismissed = ""
    const restore = () => delete lane.dataset.tipDismissed
    lane.addEventListener("pointerleave", restore, { once: true })
    lane.addEventListener("focusout", restore, { once: true })
  }

  showCards(fan) {
    if (!this.hasCrowdTarget || !("tipsHidden" in this.crowdTarget.dataset) || fan === this.dismissedFan) return
    delete this.crowdTarget.dataset.tipsHidden
  }

  clearTimers() {
    clearTimeout(this.pollTimer)
    clearTimeout(this.gapTimer)
  }

  // The next poll: 30 s after the last answer, doubling with every failure in a row.
  schedule() {
    this.clearTimers()
    if (this.stopped || document.hidden) return
    const delay = this.live ? LIVE_POLL_MS : Math.min(POLL_MS * 2 ** this.failures, MAX_BACKOFF_MS)
    this.pollTimer = setTimeout(() => this.refresh(), delay)
  }

  // The socket came up or went down (boss_live_controller.js). A reconnect (`catchUp`) and a drop ask for the stage right away.
  liveState({ live, catchUp }) {
    if (this.stopped) return
    this.live = Boolean(live)
    if (catchUp || !this.live) this.refresh()
    else this.schedule()
  }

  // Ask now (or as soon as MIN_GAP_MS since the last request allows, and after the one in flight).
  refresh() {
    if (this.stopped || document.hidden) return
    clearTimeout(this.pollTimer)
    if (this.inFlight) {
      this.again = true
      return
    }
    const wait = this.lastAt + MIN_GAP_MS - Date.now()
    if (wait > 0) {
      clearTimeout(this.gapTimer)
      this.gapTimer = setTimeout(() => this.refresh(), wait)
      return
    }
    this.load()
  }

  async load() {
    this.inFlight = true
    this.lastAt = Date.now()
    this.abort = new AbortController()
    try {
      // "no-cache": the browser asks the server every time (it answers 304 by ETag when nothing changed) and hands over the body.
      const response = await fetch(this.urlValue, { headers: { Accept: "application/json" }, credentials: "same-origin", cache: "no-cache", signal: this.abort.signal })
      const json = response.ok && !response.redirected && (response.headers.get("Content-Type") || "").includes("json")
      if (json) {
        this.draw(await response.json())
        this.failures = 0
      } else if (response.status === 429 || response.status >= 500) {
        this.failures += 1
      } else {
        this.stop() // signed out, not onboarded or gone: nothing to keep asking
        return
      }
    } catch (error) {
      if (error.name === "AbortError") return
      this.failures += 1
    } finally {
      this.inFlight = false
    }
    if (this.stopped) return
    if (this.again) {
      this.again = false
      this.refresh()
    } else {
      this.schedule()
    }
  }

  // ---- drawing ----

  draw(data) {
    if (!data || typeof data !== "object") return
    const previousState = this.currentState()
    const previousName = this.hasNameTarget ? this.nameTarget.textContent.trim() : ""
    const swapped = this.swapBoss(data)
    if (typeof data.damage_text === "string") this.element.dataset.damageText = data.damage_text // the viewer's own sentence, kept for live pushes
    // The viewer's own circle key comes only with a poll's answer (a push has nobody marked `you`). Keep it whenever it is there, not only
    // when this answer swapped the boss: after a push-initiated swap the poll that follows is about the same boss and still has to store it.
    if (typeof data.own_key === "string") this.element.dataset.bossLiveOwnKeyValue = data.own_key
    this.setState(data.state)
    this.setBar(data)
    this.setPreview(data, swapped)
    this.drawSticker(data)
    this.drawEvent(data)
    this.setText(this.hasHealthTextTarget && this.healthTextTarget, data.health_text)
    this.setText(this.hasSummaryTarget && this.summaryTarget, this.summaryWords(data))
    this.setText(this.hasPlateTarget && this.plateTarget, data.health_text)
    this.setText(this.hasNameTarget && this.nameTarget, data.boss_name)
    if (this.hasNameTarget && typeof data.boss_name === "string") this.nameTarget.title = data.boss_name // the whole name where the bar cuts it short
    if (typeof data.boss_name === "string") this.setText(this.hasBossLabelTarget && this.bossLabelTarget, `${data.boss_name}, boss, health`)
    this.setText(this.hasArenaTarget && this.arenaTarget, data.arena_text)
    // `crew` (a poll only): teammates who coded but were left out of the twelve. A push has nobody's team in it, so it never puts a teammate to rest.
    if (this.hasCrowdTarget) this.drawFighters(Array.isArray(data.fighters) ? data.fighters.slice(0, SLOTS) : [], Array.isArray(data.crew) ? data.crew : [], "own_key" in data)
    this.announceChange(data, { swapped, previousState, previousName })
    // A push has nothing about the viewer: ask once for their own circle and sentence on the new boss (a poll's answer already has them).
    if (swapped && !("own_key" in data)) this.refresh()
  }

  // The free-sticker bar: filled, written and (once unlocked) swapped for the claim link. Only a poll carries it (a push has nothing about the viewer).
  drawSticker(data) {
    if (!this.hasStickerTarget || !("sticker" in data)) return
    const sticker = data.sticker
    if (sticker === null) {
      this.stickerTarget.hidden = true
      return
    }
    if (!sticker || typeof sticker !== "object") return
    this.stickerTarget.hidden = false
    const target = Number.isFinite(sticker.target) && sticker.target > 0 ? sticker.target : null
    if (this.hasStickerBarTarget && target && Number.isFinite(sticker.minutes)) {
      this.stickerBarTarget.max = target
      this.stickerBarTarget.value = Math.min(target, Math.max(0, sticker.minutes))
      if (typeof sticker.label === "string") {
        this.stickerBarTarget.setAttribute("aria-valuetext", sticker.label)
        this.stickerBarTarget.textContent = sticker.label
      }
    }
    this.setText(this.hasStickerTextTarget && this.stickerTextTarget, sticker.text)
    const unlocked = sticker.unlocked === true
    if (this.hasStickerLockedTarget) this.stickerLockedTarget.hidden = unlocked
    if (this.hasStickerClaimTarget) {
      const wasHidden = this.stickerClaimTarget.hidden
      this.stickerClaimTarget.hidden = !unlocked
      if (unlocked && wasHidden && this.hasStickerNoteTarget) this.stickerNoteTarget.textContent = "Your free sticker is ready to claim."
    }
  }

  // The ship event's line in the Quests card (dashboard/ship_event/_line; once in the card and once in the phone sheet): the words the server wrote, the bar, the pink when earned.
  // Only a poll carries it. A line that is not on the page (the flag is off, no event) is left alone, and so is its kind (a claimed line is a link and comes with a reload).
  drawEvent(data) {
    const event = data.ship_event
    if (!event || typeof event !== "object" || !this.hasEventLineTarget) return
    const earned = event.state === "earned"
    this.eventTitleTargets.forEach((element) => this.setText(element, event.title))
    this.eventSubTargets.forEach((element) => this.setText(element, event.sub))
    this.eventLineTargets.forEach((element) => {
      if (typeof event.words === "string") element.setAttribute("aria-label", event.words)
      element.classList.toggle("ship-event-line--earned", earned)
    })
    this.eventBarTargets.forEach((element) => {
      if (Number.isFinite(event.goal) && event.goal > 0 && Number.isFinite(event.shipped)) {
        element.max = event.goal
        element.value = Math.min(event.goal, Math.max(0, event.shipped))
      }
      element.hidden = earned || event.state === "claimed"
    })
  }

  // The stage's state class (stage--in-progress, stage--none). An unknown or missing state leaves the page as it is.
  setState(state) {
    const name = typeof state === "string" ? state.replaceAll("_", "-") : ""
    if (!STATES.includes(name)) return
    this.element.classList.remove(...STATES.map((known) => `stage--${known}`))
    this.element.classList.add(`stage--${name}`)
  }

  currentState() {
    return STATES.find((name) => this.element.classList.contains(`stage--${name}`))
  }

  // Says in words, on the stage and to screen readers (the polite status line under the health bar), that the next boss arrived and how
  // much health it really has (shipped hours can land on it in the same moment). A boss only ever changes because the one on the stage fell,
  // so the old boss's name leads: "<previous> was defeated. <new> has appeared at full health." Nothing is said for a redraw that changed
  // nothing of the kind (health ticking down, people coming and going) and nothing on the first draw of a page (the server fills the line in
  // for a boss that took over within the last day).
  announceChange(data, { swapped, previousState, previousName }) {
    if (!this.hasAnnounceTarget || !swapped || typeof data.boss_name !== "string") return
    const fell = previousState === "in-progress" && previousName ? `${previousName} was defeated. ` : ""
    const message = `${fell}${data.boss_name} has appeared${this.healthWords(data)}.`
    if (this.announceTarget.textContent !== message) this.announceTarget.textContent = message
  }

  // " at full health", or ", 466 of 500 HP left" when hits have already landed on the boss that just arrived (the plate says "466/500", which a
  // screen reader would not read well). Nothing when it is not standing or the payload has no HP numbers.
  healthWords(data) {
    if (data.state !== "in_progress" || !Number.isInteger(data.hp_left) || !Number.isInteger(data.hp_total)) return ""
    return data.hp_left === data.hp_total ? " at full health" : `, ${data.hp_left} of ${data.hp_total} HP left`
  }

  // The page shows one boss (data-boss-id); a payload about a different one means the next boss took over. Returns true when it swapped.
  swapBoss(data) {
    const next = data.boss_id == null ? "" : String(data.boss_id)
    const current = this.element.dataset.bossId || ""
    if (!next || !current || next === current) return false

    this.element.dataset.bossId = next
    this.element.dataset.damageText = ""
    this.element.dataset.bossLiveOwnKeyValue = typeof data.own_key === "string" ? data.own_key : ""
    this.setArt(data.art)
    if (this.hasBarTarget) this.barTarget.value = Math.min(100, Math.max(0, typeof data.health_percent === "number" ? data.health_percent : 100)) // no flash: it is a new boss, not a hit
    this.syncDepth()
    if (this.hasCrowdTarget) {
      if (this.crowdTarget.contains(document.activeElement)) this.crowdTarget.focus({ preventScroll: true })
      this.crowdTarget.replaceChildren() // the old boss's circles go at once; the new boss's are drawn right after
    }
    return true
  }

  // The boss's picture: only an address on this site (the built-in pictures and the uploaded ones are both served by it).
  setArt(art) {
    if (!art || typeof art !== "object" || !this.hasArtTarget) return
    const image = this.artTarget
    if (typeof art.url === "string" && /^\/(?!\/)[A-Za-z0-9_\-./]+(\?v=[0-9a-f]{1,12})?$/.test(art.url) && image.getAttribute("src") !== art.url) image.setAttribute("src", art.url)
    if (typeof art.alt === "string") image.setAttribute("alt", art.alt)
    if (Number.isInteger(art.width) && art.width > 0) image.setAttribute("width", String(art.width))
    if (Number.isInteger(art.height) && art.height > 0) image.setAttribute("height", String(art.height))
    if (this.hasRingTarget) this.ringTarget.classList.toggle("stage__ring--cutout", art.cutout === true)
  }

  setText(element, value) {
    if (element && typeof value === "string" && element.textContent !== value) element.textContent = value
  }

  setBar(data) {
    if (!this.hasBarTarget) return
    const percent = typeof data.health_percent === "number" ? data.health_percent : NaN
    if (Number.isFinite(percent)) {
      const next = Math.min(100, Math.max(0, percent))
      if (next < this.barTarget.value) this.hit()
      this.barTarget.value = next
      this.syncDepth()
    }
    if (typeof data.health_text === "string") this.barTarget.textContent = data.health_text
  }

  // The hidden sentence beside the bar: the summary, then the preview's sentence when there is one (not a live region: it changes every minute).
  // Not a string when the payload has no summary, and then nothing is touched.
  summaryWords(data) {
    if (typeof data.summary !== "string") return undefined
    return typeof data.preview_text === "string" && data.preview_text ? `${data.summary} ${data.preview_text}` : data.summary
  }

  // The segment as the page has it (the server rendered the numbers as data attributes): [left, percent], or null when there is none.
  previewFromPage() {
    if (!this.hasPreviewTarget || this.previewTarget.hidden) return null
    return { left: Number(this.previewTarget.dataset.left), percent: Number(this.previewTarget.dataset.percent) }
  }

  // A payload says what the segment is now: a `preview` object draws it, null removes it, a missing key (a payload from before this existed)
  // leaves it alone, except on a new boss, whose segment is not the old one's. Never wider than the health left (the bar is a percent of it).
  setPreview(data, swapped) {
    if (typeof data.preview_tip === "string" && this.hasPreviewTipTarget) {
      this.previewTipTarget.textContent = data.preview_tip // the card's one short line
      this.sizePreviewTip()
    }
    if (typeof data.preview_text === "string" && this.hasPreviewHitTarget) {
      this.previewHitTarget.querySelector(".stage__preview-hit")?.setAttribute("aria-label", data.preview_text) // the full sentence, as the hidden summary carries it
    }
    if ("preview" in data || swapped) {
      const preview = data.preview && typeof data.preview === "object" ? data.preview : null
      const left = Number.isFinite(data.health_percent) ? data.health_percent : Number(this.previewTarget?.dataset.left)
      this.drawPreview(preview && Number.isFinite(preview.percent) ? { left, percent: preview.percent } : null)
    } else if (Number.isFinite(data.health_percent) && this.hasPreviewTarget && !this.previewTarget.hidden) {
      this.drawPreview({ left: data.health_percent, percent: Number(this.previewTarget.dataset.percent) }) // the bar moved, the segment follows it
    }
  }

  // The card hugs its one line, and the stylesheet centers it under the segment inside the bar, which needs its width: measured here (the card is only
  // visibility:hidden when closed, so it has a size), and again once the fonts are in.
  sizePreviewTip() {
    if (!this.hasPreviewHitTarget) return
    const lane = this.previewHitTarget
    const measure = () => {
      const width = lane.querySelector(".stage__preview-tip")?.getBoundingClientRect().width
      if (width) lane.style.setProperty("--tip-w", `${Math.ceil(width)}px`)
    }
    lane.style.removeProperty("--tip-w")
    measure()
    document.fonts?.ready?.then(() => { lane.style.removeProperty("--tip-w"); measure() })
  }

  // Draws the segment, or hides it: without a value, or with under one percent (nothing to see; NaN fails the comparison too).
  drawPreview(preview) {
    if (!this.hasPreviewTarget) return
    const element = this.previewTarget
    const left = preview ? Math.min(100, Math.max(0, preview.left)) : NaN
    const percent = preview ? Math.min(left, Math.max(0, preview.percent)) : NaN
    const lane = this.hasPreviewHitTarget ? this.previewHitTarget : null // the card's lane follows the segment: same place, same visibility
    if (!(percent >= 1)) {
      element.hidden = true
      if (lane) lane.hidden = true
      this.syncDepth()
      return
    }
    element.hidden = false
    if (lane) {
      lane.hidden = false
      lane.dataset.left = String(left)
      lane.dataset.percent = String(percent)
      lane.style.setProperty("--left", String(left))
      lane.style.setProperty("--preview", String(percent))
      this.sizePreviewTip()
    }
    element.dataset.left = String(left)
    element.dataset.percent = String(percent)
    element.style.setProperty("--left", String(left)) // CSSOM, not a style attribute: the content security policy allows it
    element.style.setProperty("--preview", String(percent))
    this.syncDepth()
  }

  // The bar's three depths (dashboard.css, the stepped slab): --depth-a is where the plain health ends, --depth-b where the health left ends (the pending damage lies
  // between them), in percent of the bar, set on the bar's box. Read from the bar and the segment as they are now, so any change to either calls this.
  syncDepth() {
    if (!this.hasBarTarget) return
    const wrap = this.barTarget.closest(".stage__bar-wrap")
    if (!wrap) return
    const left = Math.min(100, Math.max(0, Number(this.barTarget.value) || 0))
    const shown = this.hasPreviewTarget && !this.previewTarget.hidden
    const pending = shown ? Math.min(left, Math.max(0, Number(this.previewTarget.dataset.percent) || 0)) : 0
    wrap.style.setProperty("--depth-a", String(left - pending))
    wrap.style.setProperty("--depth-b", String(left))
  }

  // The boss took damage: a short flash on its bar (motion only; the bar itself glides by its CSS transition).
  hit() {
    if (!this.motion()) return
    this.barTarget.classList.remove("stage__bar--hit")
    void this.barTarget.offsetWidth // lets the same animation start again
    this.barTarget.classList.add("stage__bar--hit")
    clearTimeout(this.hitTimer)
    this.hitTimer = setTimeout(() => this.barTarget.classList.remove("stage__bar--hit"), 700)
  }

  drawFighters(fighters, crew = [], poll = true) {
    const crowd = this.crowdTarget
    const present = new Map()
    crowd.querySelectorAll(":scope > .stage__fan").forEach((li) => {
      if (!li.classList.contains("stage__fan--leaving")) present.set(li.dataset.fighterKey, li)
    })
    const wanted = new Set(fighters.map((fighter) => fighter.key))
    // Your own circle stays even when a push (which has nobody marked `you`) does not list you: you are always in front of the boss's feet.
    const own = this.element.dataset.bossLiveOwnKeyValue
    if (own) wanted.add(own)
    // Your teammates stay on the ground whether or not they coded in the last day (the page draws them at rest); on a poll, one who is not listed (nor in `crew`) any more goes to rest.
    const listed = new Set([ ...fighters, ...crew ].map((fighter) => fighter.key))
    const crewKeys = new Set(this.crewKeysValue)
    crewKeys.forEach((key) => wanted.add(key))
    present.forEach((li, key) => {
      if (!wanted.has(key)) this.leave(li)
      else if (poll && crewKeys.has(key) && key !== own && !listed.has(key)) this.rest(li)
    })
    // A teammate left out of the twelve who coded: their circle is already on the ground (the page draws the team), so it just takes the words and the size.
    crew.forEach((fighter) => { const li = present.get(fighter.key); if (li) this.fill(li, fighter) })
    // Places in use: the ones kept (`used`), and the ones kept or still shrinking away (`busy`). A newcomer takes a place nobody holds; only when every
    // place is busy with a circle that is on its way out does it take that circle's place (they overlap for a moment). Counting the leaving ones as
    // taken made a crowd that changed all at once (a tab left open for hours) fall back to one place and pile up.
    const all = [...crowd.querySelectorAll(":scope > .stage__fan")]
    const used = new Set(all.filter((li) => !li.classList.contains("stage__fan--leaving")).map((li) => this.slotOf(li)))
    const busy = new Set(all.map((li) => this.slotOf(li)))
    fighters.forEach((fighter) => {
      const li = present.get(fighter.key)
      if (li && li.dataset.linked !== ((this.linkOf(fighter) || this.isCrew(fighter)) ? "1" : "0")) {
        // Became (or stopped being) a link: swap only the circle inside, so the <li> and its running animation stay as they are.
        const old = li.querySelector(".stage__fighter")
        const hadFocus = old.contains(document.activeElement)
        const circle = this.buildCircle(fighter)
        old.replaceWith(circle)
        if (hadFocus) circle.focus({ preventScroll: true }) // the keyboard user keeps their place
        li.dataset.linked = (this.linkOf(fighter) || this.isCrew(fighter)) ? "1" : "0"
        this.fill(li, fighter)
      } else if (li) {
        this.fill(li, fighter)
      } else {
        // You stand in front of the boss's feet (place 0, as in dashboard/_stage.html.erb); everybody else takes the first free place.
        const slot = fighter.you ? 0 : this.freeSlot(used, busy)
        used.add(slot)
        busy.add(slot)
        const fresh = this.build(fighter, slot)
        this.enter(fresh)
        crowd.appendChild(fresh)
      }
    })
    this.spreadFighters()
  }

  // A teammate who has not coded in the last day: dimmed and still, with the words that say so.
  rest(li) {
    li.classList.add("stage__fan--rest")
    ;[...li.classList].filter((name) => /^stage__fan--(hit-\w+)$/.test(name)).forEach((name) => li.classList.remove(name))
    const detail = "has not coded in the last day yet"
    const title = li.querySelector(".stage__tip-title")
    const line = li.querySelector('.stage__tip [data-line="detail"]')
    if (line) { this.setText(line, detail); line.hidden = false }
    li.querySelector(".stage__fighter")?.setAttribute("aria-label", `Your team: ${title?.textContent || ""}: ${detail}.`)
  }

  slotOf(li) {
    const match = [...li.classList].map((name) => name.match(/^stage__fan--p(\d+)$/)).find(Boolean)
    return match ? Number(match[1]) : 0
  }

  freeSlot(used, busy = used) {
    for (let slot = 1; slot <= SLOTS; slot++) if (!busy.has(slot)) return slot
    for (let slot = 1; slot <= SLOTS; slot++) if (!used.has(slot)) return slot
    return 1
  }

  // Two circles on one place (a page from before this fix, a stale class) are pulled apart: the later one takes a free place.
  spreadFighters() {
    const seen = new Set()
    const active = [...this.crowdTarget.querySelectorAll(":scope > .stage__fan:not(.stage__fan--leaving)")]
    active.forEach((li) => { const slot = this.slotOf(li); if (slot > 0) seen.add(slot) })
    const taken = new Set()
    active.forEach((li) => {
      const slot = this.slotOf(li)
      if (slot === 0) return
      if (!taken.has(slot)) { taken.add(slot); return }
      const free = Array.from({ length: SLOTS }, (_, i) => i + 1).find((n) => !seen.has(n) && !taken.has(n))
      if (!free) return
      li.classList.remove(`stage__fan--p${slot}`)
      li.classList.add(`stage__fan--p${free}`)
      taken.add(free)
    })
  }

  linkOf(fighter) {
    return typeof fighter.path === "string" && /^https:\/\/hackclub\.enterprise\.slack\.com\/team\/[A-Z0-9]{6,20}$/.test(fighter.path) ? fighter.path : null
  }

  // The address of a player's Slack picture (this app's own copy, never Slack), only when it has exactly the shape the server makes.
  avatarOf(fighter) {
    const url = fighter.avatar_url
    return typeof url === "string" && /^\/players\/[a-z0-9]{10,12}\/avatar\?v=[0-9a-f]{1,10}$/.test(url) ? url : null
  }

  // The picture in place of the initial, or the initial again when there is no picture (turned off, deleted, not fetched).
  setAvatar(circle, fighter) {
    const url = this.avatarOf(fighter)
    let image = circle.querySelector("img.avatar__img")
    if (!url) {
      if (image) circle.textContent = fighter.initial || ""
      return
    }
    if (!image) {
      circle.textContent = ""
      image = document.createElement("img")
      image.className = "avatar__img"
      image.alt = ""
      image.width = 128
      image.height = 128
      image.draggable = false
      image.decoding = "async"
      circle.appendChild(image)
    }
    if (image.getAttribute("src") !== url) image.setAttribute("src", url)
  }

  motion() {
    return window.matchMedia("(prefers-reduced-motion: no-preference)").matches
  }

  enter(li) {
    if (!this.motion()) return
    li.classList.add("stage__fan--entering")
    setTimeout(() => li.classList.remove("stage__fan--entering"), ENTER_MS)
  }

  // Someone is leaving the stage: if the keyboard focus is on them, hand it to the next circle (or the list) first, so it never drops to the
  // top of the page.
  releaseFocus(li) {
    if (!li.contains(document.activeElement)) return
    const next = [li.nextElementSibling, li.previousElementSibling].find((sibling) => sibling?.matches(".stage__fan:not(.stage__fan--leaving)"))
    ;(next?.querySelector(".stage__fighter") || this.crowdTarget).focus({ preventScroll: true })
  }

  leave(li) {
    this.releaseFocus(li)
    if (!this.motion()) {
      li.remove()
      return
    }
    li.classList.add("stage__fan--leaving")
    setTimeout(() => li.remove(), LEAVE_MS)
  }

  // The same markup as app/views/dashboard/_fighter.html.erb.
  build(fighter, slot) {
    const href = this.linkOf(fighter)
    const tipId = `fighter-tip-${fighter.key}`
    const li = document.createElement("li")
    li.dataset.fighterKey = fighter.key
    li.dataset.linked = (href || this.isCrew(fighter)) ? "1" : "0"
    li.className = ["stage__fan", `stage__fan--p${slot}`, ...this.motionClasses(fighter)].join(" ")
    li.appendChild(this.buildCircle(fighter))

    const tip = document.createElement("span")
    tip.className = "stage__tip"
    tip.id = tipId
    tip.setAttribute("aria-hidden", "true") // the circle's aria-label says the same words
    const title = document.createElement("strong")
    title.className = "stage__tip-title"
    tip.appendChild(title)
    ;["detail"].forEach((name) => {
      const line = document.createElement("span")
      line.dataset.line = name
      tip.appendChild(line)
    })
    li.appendChild(tip)

    this.fill(li, fighter)
    return li
  }

  // One person's own rhythm as classes (stage__fan--da3 ...): a whole number in each step's range, or the middle of the range when the
  // payload has none, so a circle never ends up with no class of a kind.
  motionClasses(fighter) {
    const motion = fighter.motion && typeof fighter.motion === "object" ? fighter.motion : {}
    return Object.entries(MOTION_STEPS).map(([name, count]) => {
      const step = Number.isInteger(motion[name]) ? motion[name] : Math.floor(count / 2)
      return `stage__fan--${name}${Math.min(count - 1, Math.max(0, step))}`
    })
  }

  // You and your teammates open the team pop-up (the same pop-up as the "+" places; the page names the address and the teammates' keys only when the `team` flag is on).
  isCrew(fighter) {
    return Boolean(this.crewUrlValue) && (fighter.you === true || this.crewKeysValue.includes(fighter.key))
  }

  // The circle itself: the team pop-up for you and your teammates, a link to their profile, or a plain circle you can focus.
  buildCircle(fighter) {
    const href = this.linkOf(fighter)
    let circle
    if (this.isCrew(fighter)) {
      circle = document.createElement("a")
      circle.href = this.crewUrlValue
      circle.dataset.turboFrame = "crew_invite"
      circle.dataset.crew = "1"
      circle.className = `stage__fighter avatar avatar--tone-${Math.min(11, Math.max(0, Number(fighter.tone) || 0))}`
      circle.textContent = fighter.initial || ""
    } else if (href) {
      circle = document.createElement("a")
      circle.href = href
      circle.target = "_blank"
      circle.rel = "noopener"
      circle.className = `stage__fighter avatar avatar--tone-${Math.min(11, Math.max(0, Number(fighter.tone) || 0))}`
      circle.textContent = fighter.initial || ""
    } else {
      circle = document.createElement("span")
      circle.className = `stage__fighter stage__fighter--anonymous avatar avatar--tone-${Math.min(11, Math.max(0, Number(fighter.tone) || 0))}`
      circle.textContent = fighter.initial || ""
      circle.tabIndex = 0
      circle.setAttribute("role", "img")
    }
    return circle
  }

  // Put one person's current words and classes on their circle (size and hit are classes, so the CSS transitions animate the change).
  fill(li, fighter) {
    ;[...li.classList].filter((name) => MANAGED_CLASS.test(name)).forEach((name) => li.classList.remove(name))
    li.classList.add(`stage__fan--s${Math.min(5, Math.max(1, Number(fighter.size) || 1))}`)
    if (fighter.tier === "ship" || fighter.tier === "code") li.classList.add(`stage__fan--hit-${fighter.tier}`)
    if (fighter.you) li.classList.add("stage__fan--you")
    li.classList.remove("stage__fan--rest") // they coded: back at full strength

    const circle = li.querySelector(".stage__fighter")
    circle.setAttribute("aria-label", (circle.dataset.crew ? "Your team: " : "") + String(fighter.label || ""))
    this.setAvatar(circle, fighter)
    const tip = li.querySelector(".stage__tip")
    this.setText(tip.querySelector(".stage__tip-title"), String(fighter.title || ""))
    ;["detail"].forEach((name) => {
      const line = tip.querySelector(`[data-line="${name}"]`)
      this.setText(line, String(fighter[name] || ""))
      line.hidden = !fighter[name]
    })
  }
}
