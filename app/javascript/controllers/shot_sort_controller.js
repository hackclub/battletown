import { Controller } from "@hotwired/stimulus"
import Sortable from "sortablejs"

// Drag the screenshots into order, as Playground does: the tiles slide out of the way while one is dragged, and dropping saves the new order over fetch
// with no page reload. The first tile is the primary screenshot. A failed save puts the tiles back.
export default class extends Controller {
  static values = { url: String }

  connect() {
    this.sortable = Sortable.create(this.element, {
      animation: 180,
      draggable: ".snapshot-tile[data-position]:not(.snapshot-tile--drop)",
      filter: ".snapshot-tile__remove",
      preventOnFilter: false,
      ghostClass: "is-ghost",
      chosenClass: "is-chosen",
      dragClass: "is-dragging",
      forceFallback: true,
      fallbackOnBody: false,
      fallbackTolerance: 4,
      scroll: true,
      onStart: () => { this.before = this.tiles().map((tile) => tile.dataset.position) },
      onEnd: (event) => { if (event.oldIndex !== event.newIndex) this.save() }
    })
  }

  disconnect() { this.sortable?.destroy() }

  tiles() { return [...this.element.querySelectorAll(".snapshot-tile[data-position]:not(.snapshot-tile--drop)")] }

  async save() {
    const tiles = this.tiles()
    const order = tiles.map((tile) => Number(tile.dataset.position))
    this.status("Saving order...")
    let ok = false
    try {
      const response = await fetch(this.urlValue, {
        method: "PATCH",
        headers: { "Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content || "" },
        body: JSON.stringify({ order })
      })
      ok = response.ok
    } catch (_) { ok = false }
    if (!ok) {
      this.sortable.sort(this.before)
      return this.status("Could not reorder")
    }
    // The server renumbered the pictures 1..n in this order: the tiles' own positions follow (the pictures on screen are already right).
    tiles.forEach((tile, index) => {
      const position = String(index + 1)
      const old = tile.dataset.position
      tile.dataset.position = position
      tile.querySelectorAll("a[href]").forEach((a) => { a.href = a.href.replace(new RegExp(`/${old}$`), `/${position}`) })
      tile.querySelectorAll("form").forEach((form) => { form.action = form.action.replace(new RegExp(`/${old}$`), `/${position}`) })
      tile.querySelector(".snapshot-tile__remove")?.setAttribute("aria-label", `Remove screenshot ${position}`)
    })
    this.before = tiles.map((tile) => tile.dataset.position)
    this.status("Order saved")
  }

  status(text) {
    this.element.closest("[data-controller~='inline-edit']")?.querySelector("[data-inline-edit-target='status']")?.replaceChildren(text)
  }
}
