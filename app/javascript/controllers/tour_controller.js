import { Controller } from "@hotwired/stimulus"

// The dashboard tour (dashboard/_tour): coach marks. One bubble points at one part of the stage at a time, with Skip and Next (Done on the last stop), and a ring
// is drawn around that part. The dashboard stays visible and nothing is dimmed; a transparent shield only stops stray clicks from opening a pop-up mid-tour.
//   - Starts by itself once (data-tour-auto-value), a moment after load and only when no <dialog> is open: the guide question and the sticker offer open by
//     themselves, so it waits for them to close. A click on any [data-tour-replay] (the gear menu's "Tour" item) starts it again at any time.
//   - A stop whose part is not on the page (or has no size) is left out; each stop lists its parts in data-tour-selector, `|` between alternatives.
//   - The part is scrolled into view, the bubble goes below it (else above it, else pinned to the bottom of the window) and always stays inside the window, so it
//     works on a phone; it follows scrolling, resizing and layout changes while a stop is showing.
//   - Escape and Skip end it, like Done. Ending it POSTs the seen-endpoint (a player only ever gets it once by itself, on any device). Focus goes to the
//     Next button at each stop, Tab stays between Skip and Next, and focus goes back to where it was when the tour ends.
const MARGIN = 12 // the least gap between the bubble and the window's edges, px
const RING_PAD = 6 // the ring stands this far outside the part, px
const ARROW = 10 // how far the arrow reaches out of the bubble, px

export default class extends Controller {
  static targets = [ "step", "shield", "ring", "bubble", "text", "count", "next", "arrow" ]
  static values = { auto: Boolean, seenUrl: String }

  connect() {
    this.active = false
    this.onClick = (event) => {
      const trigger = event.target.closest?.("[data-tour-replay]")
      if (!trigger) return
      event.preventDefault()
      this.replay(trigger)
    }
    this.onBeforeCache = () => this.stop()
    document.addEventListener("click", this.onClick)
    document.addEventListener("turbo:before-cache", this.onBeforeCache)
    if (this.autoValue) this.autoTimer = setTimeout(() => this.startWhenQuiet(), 800)
  }

  disconnect() {
    clearTimeout(this.autoTimer)
    document.removeEventListener("click", this.onClick)
    document.removeEventListener("turbo:before-cache", this.onBeforeCache)
    if (this.onDialogClose) document.removeEventListener("close", this.onDialogClose, true)
    this.stop()
  }

  // The first start: not over a pop-up. A <dialog>'s close event does not bubble, so listen for it while capturing.
  startWhenQuiet() {
    if (this.active || !this.element.isConnected) return
    if (document.querySelector("dialog[open]")) {
      this.onDialogClose = () => {
        document.removeEventListener("close", this.onDialogClose, true)
        this.onDialogClose = null
        this.autoTimer = setTimeout(() => this.startWhenQuiet(), 500)
      }
      document.addEventListener("close", this.onDialogClose, true)
      return
    }
    this.start()
  }

  replay(trigger) {
    if (this.active) return
    const menu = trigger.closest("details")
    if (menu?.open) menu.open = false
    this.start(menu?.querySelector("summary") || null)
  }

  start(returnTo = null) {
    if (this.active) return
    this.stops = this.stepTargets.map((step) => ({ text: step.textContent.trim(), selectors: step.dataset.tourSelector.split("|") })).filter((stop) => this.find(stop))
    if (this.stops.length === 0) return
    this.active = true
    this.index = 0
    this.returnTo = returnTo || document.activeElement
    this.element.hidden = false
    this.shieldTarget.hidden = false
    this.ringTarget.hidden = false
    this.bubbleTarget.hidden = false
    this.onKey = (event) => this.key(event)
    this.onMove = () => this.schedulePlace()
    document.addEventListener("keydown", this.onKey, true)
    window.addEventListener("resize", this.onMove)
    window.addEventListener("scroll", this.onMove, { passive: true, capture: true })
    this.watch = setInterval(() => this.place(), 400) // images and live updates move things after a stop is shown
    this.show(0)
  }

  stop() {
    if (!this.active) return
    this.active = false
    clearInterval(this.watch)
    cancelAnimationFrame(this.frame)
    document.removeEventListener("keydown", this.onKey, true)
    window.removeEventListener("resize", this.onMove)
    window.removeEventListener("scroll", this.onMove, { capture: true })
    this.element.hidden = true
    this.shieldTarget.hidden = true
    this.ringTarget.hidden = true
    this.bubbleTarget.hidden = true
    const back = this.returnTo
    this.returnTo = null
    if (back?.isConnected && back !== document.body) back.focus({ preventScroll: true })
  }

  // Done and Skip both end it and count as seen.
  finish() {
    if (!this.active) return
    this.stop()
    fetch(this.seenUrlValue, {
      method: "POST", keepalive: true, credentials: "same-origin",
      headers: { Accept: "application/json", "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content || "" }
    }).catch(() => {})
  }

  next() {
    if (this.index >= this.stops.length - 1) this.finish()
    else this.show(this.index + 1)
  }

  skip() { this.finish() }

  show(index) {
    this.index = index
    const stop = this.stops[index]
    const last = index === this.stops.length - 1
    this.textTarget.textContent = stop.text
    this.countTarget.textContent = `${index + 1} of ${this.stops.length}`
    this.nextTarget.textContent = last ? "Done" : "Next"
    const target = this.find(stop)
    if (target) {
      const rect = target.getBoundingClientRect()
      // Only a part that is not fully in the window is scrolled to: a nearly window-tall one is lined up with its top, any other is centered.
      if (rect.top < MARGIN || rect.bottom > window.innerHeight - MARGIN) {
        target.scrollIntoView({ block: rect.height > window.innerHeight * 0.7 ? "start" : "center", inline: "nearest", behavior: "instant" })
      }
    }
    this.place()
    this.nextTarget.focus({ preventScroll: true })
  }

  key(event) {
    if (event.key === "Escape") {
      event.preventDefault()
      event.stopPropagation()
      this.finish()
    } else if (event.key === "Tab") {
      const buttons = Array.from(this.bubbleTarget.querySelectorAll("button"))
      const at = buttons.indexOf(document.activeElement)
      if (at === -1) buttons[event.shiftKey ? buttons.length - 1 : 0].focus()
      else buttons[(at + (event.shiftKey ? -1 : 1) + buttons.length) % buttons.length].focus()
      event.preventDefault()
    }
  }

  // The first of the stop's parts that is on the page and has a size. Looked up again at every placing: the band is swapped in place by the page.
  find(stop) {
    for (const selector of stop.selectors) {
      for (const element of document.querySelectorAll(selector)) {
        const rect = element.getBoundingClientRect()
        if (rect.width > 0 && rect.height > 0) return element
      }
    }
    return null
  }

  schedulePlace() {
    cancelAnimationFrame(this.frame)
    this.frame = requestAnimationFrame(() => this.place())
  }

  place() {
    if (!this.active) return
    const bubble = this.bubbleTarget
    const ring = this.ringTarget
    const arrow = this.arrowTarget
    const width = document.documentElement.clientWidth
    const height = window.innerHeight
    const target = this.find(this.stops[this.index])
    bubble.style.maxWidth = `${width - MARGIN * 2}px`
    const bubbleWidth = bubble.offsetWidth
    const bubbleHeight = bubble.offsetHeight
    if (!target) {
      ring.hidden = true
      bubble.dataset.side = "none"
      bubble.style.left = `${Math.max(MARGIN, (width - bubbleWidth) / 2)}px`
      bubble.style.top = `${Math.max(MARGIN, height - bubbleHeight - MARGIN)}px`
      return
    }
    const rect = target.getBoundingClientRect()
    ring.hidden = false
    const radius = parseFloat(getComputedStyle(target).borderTopLeftRadius) || 0
    ring.style.left = `${rect.left - RING_PAD}px`
    ring.style.top = `${rect.top - RING_PAD}px`
    ring.style.width = `${rect.width + RING_PAD * 2}px`
    ring.style.height = `${rect.height + RING_PAD * 2}px`
    ring.style.borderRadius = `${Math.min(radius, Math.min(rect.width, rect.height) / 2) + RING_PAD}px`

    const need = bubbleHeight + RING_PAD + ARROW + 2
    const below = height - rect.bottom - MARGIN >= need
    const above = rect.top - MARGIN >= need
    const side = below ? "below" : above ? "above" : "none"
    const centerX = (Math.max(rect.left, 0) + Math.min(rect.right, width)) / 2
    const left = Math.min(Math.max(centerX - bubbleWidth / 2, MARGIN), Math.max(MARGIN, width - bubbleWidth - MARGIN))
    let top
    if (side === "below") top = rect.bottom + RING_PAD + ARROW
    else if (side === "above") top = rect.top - RING_PAD - ARROW - bubbleHeight
    else top = Math.max(MARGIN, height - bubbleHeight - MARGIN) // no room beside the part: pinned to the bottom of the window, over its lower part
    bubble.dataset.side = side
    bubble.style.left = `${left}px`
    bubble.style.top = `${top}px`
    arrow.style.left = `${Math.min(Math.max(centerX - left, 28), Math.max(28, bubbleWidth - 28))}px`
  }
}
