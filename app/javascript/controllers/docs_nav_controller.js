import { Controller } from "@hotwired/stimulus"

// The docs contents list. From 64rem it is a column that is always open; below that it is a bar that starts folded, and
// picking a section folds it again. The link of the section being read is marked aria-current="location", and on a short
// window the column scrolls itself to keep that link in sight.
//
// A section someone picks (a click in the list, a link elsewhere on the page, or the address they arrived with) stays
// marked even when it is too short or too near the end of the page to scroll up to the reading line. It is "pinned" until
// the reader scrolls: at once on a wheel, a touch drag or a scrolling key, and for anything else (dragging the scrollbar)
// once the page has moved away from where that jump left it.
const READER_SCROLLS = ["wheel", "touchmove", "keydown"]
const SCROLL_KEYS = ["ArrowUp", "ArrowDown", "PageUp", "PageDown", "Home", "End", " "]

export default class extends Controller {
  static targets = ["contents", "link"]

  connect() {
    this.wide = window.matchMedia("(min-width: 64rem)")
    this.fit = () => { this.contentsTarget.open = this.wide.matches }
    this.wide.addEventListener("change", this.fit)
    this.fit()
    this.element.dataset.docsNavReady = ""
    this.escape = (event) => this.fold(event)
    this.contentsTarget.addEventListener("keydown", this.escape)

    this.sections = this.linkTargets.map((link) => document.getElementById(link.hash.slice(1))).filter(Boolean)
    if (this.sections.length === 0) return
    this.scroller = () => { this.unpinIfMoved(); this.mark() }
    this.hashed = () => this.pin(window.location.hash.slice(1))
    window.addEventListener("scroll", this.scroller, { passive: true })
    window.addEventListener("resize", this.scroller, { passive: true })
    window.addEventListener("hashchange", this.hashed)
    this.letGo = (event) => { if (event.type !== "keydown" || SCROLL_KEYS.includes(event.key)) this.pinned = null }
    READER_SCROLLS.forEach((type) => window.addEventListener(type, this.letGo, { passive: true }))
    this.hashed()
    this.mark()
  }

  disconnect() {
    this.wide.removeEventListener("change", this.fit)
    this.contentsTarget.removeEventListener("keydown", this.escape)
    if (!this.scroller) return
    window.removeEventListener("scroll", this.scroller)
    window.removeEventListener("resize", this.scroller)
    window.removeEventListener("hashchange", this.hashed)
    READER_SCROLLS.forEach((type) => window.removeEventListener(type, this.letGo))
    clearTimeout(this.settle)
  }

  // A section picked from the list: mark it at once, and fold the bar again so the section is what shows.
  pick(event) {
    this.pin(event.currentTarget.hash.slice(1))
    if (!this.wide.matches) this.contentsTarget.open = false
  }

  // Keep this section marked. The page is about to jump to it, so wait until the scrolling has stopped (no scroll for a
  // moment) and remember where it stopped; unpinIfMoved lets go once the reader scrolls away from there.
  pin(id) {
    if (!this.sections?.some((section) => section.id === id)) return
    this.pinned = id
    this.pinnedAt = null
    this.rest()
    this.mark()
  }

  rest() {
    clearTimeout(this.settle)
    this.settle = setTimeout(() => { if (this.pinned) this.pinnedAt = window.scrollY }, 200)
  }

  unpinIfMoved() {
    if (!this.pinned) return
    if (this.pinnedAt === null) return this.rest() // still jumping to the section
    if (Math.abs(window.scrollY - this.pinnedAt) > 8) this.pinned = null
  }

  // Escape folds the open bar and puts the focus back on it. The always-open column is left alone.
  fold(event) {
    if (event.key !== "Escape" || this.wide.matches || !this.contentsTarget.open) return
    this.contentsTarget.open = false
    this.contentsTarget.querySelector("summary")?.focus()
  }

  // The current section is the last heading above a line a quarter of the way down the window; at the very end of the page
  // it is the last one, so a short final section still gets marked.
  mark() {
    const line = window.innerHeight * 0.25
    let current = this.sections[0]
    this.sections.forEach((section) => { if (section.getBoundingClientRect().top <= line) current = section })
    if (window.innerHeight + window.scrollY >= document.documentElement.scrollHeight - 2) current = this.sections[this.sections.length - 1]
    current = this.sections.find((section) => section.id === this.pinned) || current
    this.linkTargets.forEach((link) => {
      if (link.hash !== `#${current.id}`) return link.removeAttribute("aria-current")
      if (link.getAttribute("aria-current") === "location") return
      link.setAttribute("aria-current", "location")
      this.show(link)
    })
  }

  // On a short window the column scrolls on its own. Keep the marked section in sight inside it, with the open page's own
  // link above it when both fit, by moving only the column (never the page).
  show(link) {
    const box = this.contentsTarget
    if (!this.wide.matches || box.scrollHeight <= box.clientHeight) return
    const frame = box.getBoundingClientRect()
    const bottom = Math.min(frame.bottom, window.innerHeight) // before the column sticks, its lower part is below the window
    const page = link.closest("li:has(> [aria-current='page'])")?.getBoundingClientRect()
    const row = link.getBoundingClientRect()
    const top = page && row.bottom - page.top <= bottom - frame.top ? page.top : row.top
    if (top < frame.top) box.scrollTop += top - frame.top
    else if (row.bottom > bottom) box.scrollTop += Math.min(row.bottom - bottom, top - frame.top)
  }
}
