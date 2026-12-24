import { Controller } from "@hotwired/stimulus"

// The goal prize's pop-up on the dashboard (shop/_item_dialog, `swap`), opened by itself the first time you can afford the goal, so you see you can claim it.
// Once per prize: the browser remembers it (localStorage, under the key the server gives: the player and the prize), nothing is stored on the server. The key
// is saved the moment it opens, so a close, a reload or a Redeem that leaves the page never brings it back. It never opens over another pop-up (the guide
// question, the free sticker, the tour, the ship pop-up, the NPS question): with one open it waits for it to close, then opens, as the ship pop-up does.
// The pop-up's own prize picture on the stage opens it any time, with or without this; without JavaScript it simply never opens by itself.
export default class extends Controller {
  static values = { key: String }

  connect() {
    if (this.seen() || this.element.open || document.documentElement.hasAttribute("data-turbo-preview")) return

    // A moment after load, so the pop-ups that open at once (the guide question, the free sticker) and the tour (it starts at 800 ms) have gone first.
    this.timer = setTimeout(() => this.openWhenQuiet(), 1000)
  }

  disconnect() {
    clearTimeout(this.timer)
    this.stopWaiting()
  }

  openWhenQuiet() {
    if (!this.element.isConnected || this.element.open || this.seen()) return

    const tour = document.querySelector('[data-controller~="tour"]')
    if (tour && !tour.hidden) { // the tour is showing: look again in a second (it is not a <dialog>, so there is no close event)
      this.timer = setTimeout(() => this.openWhenQuiet(), 1000)
      return
    }
    if (document.querySelector("dialog[open]")) {
      this.stopWaiting()
      this.onOtherClose = () => {
        this.stopWaiting()
        this.timer = setTimeout(() => this.openWhenQuiet(), 300)
      }
      document.addEventListener("close", this.onOtherClose, true)
      return
    }
    this.remember()
    this.element.showModal()
  }

  stopWaiting() {
    if (this.onOtherClose) document.removeEventListener("close", this.onOtherClose, true)
    this.onOtherClose = null
  }

  seen() {
    try { return window.localStorage.getItem(this.keyValue) === "1" } catch { return true } // no storage: never open by itself, it could not remember
  }

  remember() {
    try { window.localStorage.setItem(this.keyValue, "1") } catch { /* private mode or storage full */ }
  }
}
