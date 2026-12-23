// The ship form's one piece of motion (used by ship_form_controller, ship_shot_controller and tutorial_toggle_controller). Things that appear, vanish or move
// between lists collapse and fade over --ship-move (220ms by default) with --ship-ease, measured with the Web Animations API so `hidden` and the DOM never
// change mid-animation. prefers-reduced-motion makes every call instant. Nothing here bounces.
const FALLBACK_MS = 220
const EASE = "cubic-bezier(0.25, 0.8, 0.25, 1)"
const SIZE = ["height", "paddingTop", "paddingBottom", "marginTop", "marginBottom", "borderTopWidth", "borderBottomWidth"]

export function reduced() { return window.matchMedia("(prefers-reduced-motion: reduce)").matches }

function duration() {
  const raw = getComputedStyle(document.documentElement).getPropertyValue("--ship-move").trim()
  const value = parseFloat(raw)
  if (Number.isNaN(value)) return FALLBACK_MS
  return raw.endsWith("ms") ? value : value * 1000
}

export function shown(el) { return !el.hidden && !el.dataset.leaving }

// How much room the parent's gap gives this element: when it collapses, that gap has to go with it, or the layout jumps when it is finally removed.
function gapFor(el) {
  const parent = el.parentElement
  if (!parent) return 0
  const style = getComputedStyle(parent)
  const column = style.display.includes("grid") || (style.display.includes("flex") && style.flexDirection.startsWith("column"))
  if (!column) return 0
  const gap = parseFloat(style.rowGap) || 0
  const neighbor = [...parent.children].some((other) => other !== el && !other.hidden && getComputedStyle(other).display !== "none")
  return neighbor ? gap : 0
}

function frames(el, size) {
  if (!size) return { full: { opacity: 1, transform: "scale(1)" }, gone: { opacity: 0, transform: "scale(0.94)" } }
  const style = getComputedStyle(el)
  if (!style.height.endsWith("px")) return frames(el, false)
  const full = { opacity: 1 }
  const gone = { opacity: 0 }
  SIZE.forEach((prop) => { full[prop] = style[prop]; gone[prop] = "0px" })
  gone.marginTop = `${-gapFor(el)}px`
  return { full, gone }
}

function settle(el, anim) {
  if (el._motion !== anim) return
  anim.cancel()
  el._motion = null
  if (el._overflow !== undefined) { el.style.overflow = el._overflow; el._overflow = undefined }
}

// Runs one animation, replacing any still running on the element. Resolves true when it ran to the end, false when something replaced it.
function play(el, keyframes, size) {
  if (el._motion) el._motion.cancel()
  if (size && el._overflow === undefined) { el._overflow = el.style.overflow; el.style.overflow = "hidden" }
  const anim = el.animate(keyframes, { duration: duration(), easing: EASE, fill: "forwards" })
  el._motion = anim
  return { anim, finished: anim.finished.then(() => true, () => false) }
}

// Grows an element that was just made visible from nothing.
export function enter(el, { size = true } = {}) {
  if (reduced() || duration() <= 0) return Promise.resolve(true)
  const { full, gone } = frames(el, size)
  const { anim, finished } = play(el, [gone, full], size)
  return finished.then((ok) => { if (ok) settle(el, anim); return ok })
}

// Shrinks an element away. `done` runs the moment it is gone, before it is shown again, so the caller can hide or move it with no flash.
export function leave(el, { size = true, done } = {}) {
  if (reduced() || duration() <= 0) { done?.(); return Promise.resolve(true) }
  const { full, gone } = frames(el, size)
  const { anim, finished } = play(el, [full, gone], size)
  return finished.then((ok) => {
    if (!ok) return false
    done?.()
    settle(el, anim)
    return true
  })
}

// Shows or hides an element that uses the `hidden` attribute. `instant` skips the motion (the first draw of the page). `remove` takes it out of the page once gone.
export function reveal(el, show, { size = true, instant = false, remove = false } = {}) {
  if (show) {
    if (shown(el)) return
    delete el.dataset.leaving
    el.hidden = false
    if (!instant) enter(el, { size })
    return
  }
  if (el.hidden || el.dataset.leaving) return
  const hide = () => { delete el.dataset.leaving; el.hidden = true; if (remove) el.remove() }
  if (instant || reduced()) { hide(); return }
  el.dataset.leaving = "1"
  leave(el, { size, done: hide })
}

// Moves an element somewhere else in the page: it collapses where it is, `place` moves it, then it grows in at its new home.
export function relocate(el, place) {
  return leave(el, { done: () => { place(); enter(el) } })
}

// A short tick for a box that was just checked, and a short nudge for a number that changed.
export function pop(el) {
  if (reduced()) return
  el.animate([ { transform: "scale(1)" }, { transform: "scale(1.2)" }, { transform: "scale(1)" } ], { duration: 180, easing: EASE })
}

export function nudge(el) {
  if (reduced()) return
  el.animate([ { opacity: 0.2, transform: "translateY(-35%)" }, { opacity: 1, transform: "none" } ], { duration: 180, easing: EASE })
}
