import { Controller } from "@hotwired/stimulus"

// The dashboard's AI badge card (preship_warnings/_ai_badge): a <details> that the server renders open. It works beside account-menu, which closes it
// on a tap outside and on Escape. This remembers, in this browser only (localStorage, no migration), that the player closed it, under a key made of the
// project and the level (soft at 25%, warning at 30%), so it stays closed on later loads and opens once more when the project reaches the next level.
//   - Only a deliberate close counts: a tap on the badge, a tap outside, Escape. All three end as a `toggle` to closed. Leaving the page fires none.
//   - Opening it again forgets the close (the last state wins).
//   - The panel is hidden by CSS until `data-ready` is set here, so a remembered close never flashes the card open first.
export default class extends Controller {
  static values = { key: String }

  connect() {
    if (this.stored) this.element.open = false
    this.lastOpen = this.element.open
    this.element.dataset.ready = "1"
  }

  toggled() {
    const open = this.element.open
    if (open === this.lastOpen) return // the restore in connect(), not the player

    this.lastOpen = open
    if (open) this.forget()
    else this.remember()
  }

  get stored() {
    try { return window.localStorage.getItem(this.keyValue) === "1" } catch { return false }
  }

  remember() { try { window.localStorage.setItem(this.keyValue, "1") } catch { /* private mode: the card just opens next time */ } }

  forget() { try { window.localStorage.removeItem(this.keyValue) } catch { /* nothing to forget */ } }
}
