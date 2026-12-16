import { Controller } from "@hotwired/stimulus"

// The docs contents list. From 64rem it is a column that is always open; below that it is a bar that starts folded, and
// picking a section folds it again. The link of the section being read is marked aria-current="location", and on a short
// window the column scrolls itself to keep that link in sight.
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
    this.scroller = () => this.mark()
    window.addEventListener("scroll", this.scroller, { passive: true })
    window.addEventListener("resize", this.scroller, { passive: true })
    this.mark()
  }

  disconnect() {
    this.wide.removeEventListener("change", this.fit)
    this.contentsTarget.removeEventListener("keydown", this.escape)
    if (!this.scroller) return
    window.removeEventListener("scroll", this.scroller)
    window.removeEventListener("resize", this.scroller)
  }

  // A section picked from the folded bar: fold it again so the section is what shows.
  pick() {
    if (!this.wide.matches) this.contentsTarget.open = false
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
