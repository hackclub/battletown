import { Controller } from "@hotwired/stimulus"

// The ship pop-up on the v2 dashboard (dashboard/v2/_ship_modal), on top of the modal controller (backdrop click, Escape, closing, the page-cache reset).
// It opens by itself once the bar has reached the ship mark, and "Not now" (the close button, Escape, a click outside) PARKS it: the browser remembers that
// this window was seen (localStorage, under the key the server gives: the project and the last ship that took a window, so the next ship asks again) and
// focus goes to the Ship button standing by the progress bar (#ship-spot). Nothing is stored on the server, and the button is on the page whether or not
// this runs, so without JavaScript there is no pop-up and the button is all there is.
//
// It never opens over another pop-up: with one open (the guide question, the free sticker, the commit pop-up) it waits for it to close, then opens. A <dialog>'s
// close event does not bubble, so that is listened for while capturing (as the tour does). Leaving the page with the pop-up open (the Ship link, a Turbo
// cache snapshot) does not park it.
export default class extends Controller {
  static values = { key: String }

  connect() {
    this.leavingPage = false
    if (this.parkedAlready() || this.element.open || document.documentElement.hasAttribute("data-turbo-preview")) return

    this.openWhenQuiet()
  }

  disconnect() {
    clearTimeout(this.timer)
    this.stopWaiting()
  }

  openWhenQuiet() {
    if (!this.element.isConnected || this.element.open) return

    if (document.querySelector("dialog[open]")) {
      this.stopWaiting()
      this.onOtherClose = () => {
        this.stopWaiting()
        this.timer = setTimeout(() => this.openWhenQuiet(), 300)
      }
      document.addEventListener("close", this.onOtherClose, true)
      return
    }
    this.element.showModal()
  }

  stopWaiting() {
    if (this.onOtherClose) document.removeEventListener("close", this.onOtherClose, true)
    this.onOtherClose = null
  }

  // turbo:before-cache on the document, ahead of the modal controller's own reset (which closes the dialog): not a "Not now".
  leaving() {
    this.leavingPage = true
  }

  // close on the dialog: remember the window as seen, and hand focus to the Ship button.
  parked() {
    if (this.leavingPage) return

    this.remember()
    document.querySelector("#ship-spot a, #ship-spot button")?.focus()
  }

  parkedAlready() {
    try { return window.localStorage.getItem(this.keyValue) === "1" } catch { return false }
  }

  // Keys of this project's earlier windows go (the key is "ship-parked:<project>:<last ship>"), so they never pile up.
  remember() {
    try {
      window.localStorage.setItem(this.keyValue, "1")
      const prefix = this.keyValue.slice(0, this.keyValue.lastIndexOf(":") + 1)
      Object.keys(window.localStorage).filter((key) => key.startsWith(prefix) && key !== this.keyValue).forEach((key) => window.localStorage.removeItem(key))
    } catch { /* private mode or storage full: it just asks again next time */ }
  }
}
