import { Controller } from "@hotwired/stimulus"
import { REOPEN_KEY } from "controllers/goal_autosave_controller"

// The calendar panel on the v2 dashboard (dashboard/v2/_calendar), opened from any day of the strip. It sits on the stage, which holds both the strip's day buttons
// (the "day" targets) and the panel (the "root" and "panel" targets). It is a panel, not a modal pop-up: the strip stays lit and in reach above a soft veil, and the
// panel hangs under it with a tail pointing at the day that was clicked.
//   - Each day button carries aria-controls (the panel's id) and aria-expanded, true only on the day that opened it. Clicking that day again closes the panel;
//     clicking another day while it is open moves the tail there and keeps it open.
//   - Opening moves focus to the panel (it is named by its title). Escape, the close button, or a click outside it (on the veil or anywhere else that is not a pop-up
//     of its own) closes it, and when focus was inside the panel it goes back to the day that opened it. Tabbing on past the panel (focus lands on anything that is not the
//     panel, a day or a pop-up) closes it too, so focus is never on a control that sits dimmed under the veil with the panel still open.
//   - Where the panel hangs, and where its tail points, are measured and written as two custom properties on the root (--cal-top, --cal-tail) through the CSSOM:
//     the CSP has no inline style attributes, and the properties are all the stylesheet needs. They are measured again when the window is resized.
//   - While a pop-up is open on top, Escape and clicks belong to that pop-up and leave the panel alone.
//   - The stage gets stage--calendar-open while the panel shows, which lifts the strip above the veil. The page cache never keeps it open (turbo:before-cache).
// Without JavaScript the panel stays hidden and the days do nothing, as they do before the page has loaded.
const GAP = 14 // px between the strip and the panel: room for the tail
const TAIL_EDGE = 28 // px the tail keeps from either end of the panel

export default class extends Controller {
  static targets = ["day", "root", "panel", "close"]

  connect() {
    this.opener = null
    this.onResize = () => this.place()
    this.reopenAfterSave()
  }

  // The goal slider saves by itself and the page comes back new (goal_autosave_controller.js leaves a flag): the panel the player was in opens again, on today.
  reopenAfterSave() {
    let flagged = false
    try { flagged = sessionStorage.getItem(REOPEN_KEY) === "1"; sessionStorage.removeItem(REOPEN_KEY) } catch { return }
    if (!flagged) return

    requestAnimationFrame(() => {
      const today = this.dayTargets.find((button) => button.closest(".week-day--today")) || this.dayTargets[0]
      if (today && !this.isOpen) this.show(today)
    })
  }

  disconnect() {
    window.removeEventListener("resize", this.onResize)
  }

  get isOpen() {
    return this.hasRootTarget && !this.rootTarget.hidden
  }

  // A day was clicked.
  toggle(event) {
    const day = event.currentTarget
    if (this.isOpen && this.opener === day) return this.hide({ refocus: true })

    this.show(day)
  }

  // The close button.
  close() {
    this.hide({ refocus: true })
  }

  // turbo:before-cache: leave the page closed, with nothing to restore.
  reset() {
    this.hide({ refocus: false })
  }

  keydown(event) {
    if (event.key !== "Escape" || !this.isOpen || this.otherPopupOpen()) return

    const active = document.activeElement
    this.hide({ refocus: this.panelTarget.contains(active) || active === document.body })
  }

  clickOutside(event) {
    if (!this.isOpen) return

    const target = event.target
    if (!(target instanceof Element)) return
    // Inside the panel, on a day (toggle's job), or in a pop-up of its own: not outside.
    if (this.panelTarget.contains(target) || target.closest("[data-calendar-panel-target~='day']") || target.closest("dialog")) return

    this.hide({ refocus: false })
  }

  // Focus moved to something else (Tab went on past the panel, to the gear or the fighters sitting under the veil): the panel closes, and focus stays where it went. The days (toggle's
  // job) and a pop-up of their own are not "something else".
  focusOutside(event) {
    if (!this.isOpen) return

    const target = event.target
    if (!(target instanceof Element)) return
    if (this.panelTarget.contains(target) || target.closest("[data-calendar-panel-target~='day']") || target.closest("dialog")) return

    this.hide({ refocus: false })
  }

  show(day) {
    const wasOpen = this.isOpen
    this.opener = day
    this.rootTarget.hidden = false
    this.element.classList.add("stage--calendar-open")
    this.dayTargets.forEach((button) => button.setAttribute("aria-expanded", button === day ? "true" : "false"))
    this.place()
    window.addEventListener("resize", this.onResize)
    // Opening it moves in; moving it to another day leaves focus on the day button the person is using.
    if (!wasOpen) this.panelTarget.focus({ preventScroll: true })
  }

  hide({ refocus }) {
    if (!this.isOpen) return

    const opener = this.opener
    this.rootTarget.hidden = true
    this.element.classList.remove("stage--calendar-open")
    this.dayTargets.forEach((button) => button.setAttribute("aria-expanded", "false"))
    window.removeEventListener("resize", this.onResize)
    this.opener = null
    if (refocus) opener?.focus()
  }

  // Where the strip ends (the panel hangs under it) and where the clicked day's middle is (the tail points there).
  place() {
    if (!this.isOpen || !this.opener) return

    const stage = this.element.getBoundingClientRect()
    const strip = (this.opener.closest(".stage__week") || this.opener).getBoundingClientRect()
    this.rootTarget.style.setProperty("--cal-top", `${Math.round(strip.bottom - stage.top + GAP)}px`)

    const panel = this.panelTarget.getBoundingClientRect()
    const day = this.opener.getBoundingClientRect()
    const middle = day.left + day.width / 2 - panel.left
    const tail = Math.min(Math.max(middle, TAIL_EDGE), Math.max(panel.width - TAIL_EDGE, TAIL_EDGE))
    this.rootTarget.style.setProperty("--cal-tail", `${Math.round(tail)}px`)
  }

  // A modal pop-up is open (it is in the top layer, over the panel): it handles its own Escape.
  otherPopupOpen() {
    return document.querySelector("dialog[open]") !== null
  }
}
