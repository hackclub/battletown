import { Controller } from "@hotwired/stimulus"

// One row of the project edit page, version b (app/views/project_fields/): a Turbo Frame that is either read (its value and a Change or Add button) or open (its field,
// Save and Cancel). Turbo swaps the frame's content and drops focus on <body>, so this puts it back:
//  - a row that opened puts focus in its first field (or on the Hackatime list's line), and takes the "Saved" mark off the other rows;
//  - a row that closed with Cancel, or was saved, puts focus on its own Change or Add button;
//  - a saved row also puts the new name in the page title (a rename shows in the tab).
// Without JavaScript none of this runs and the rows are plain pages.
export default class extends Controller {
  connect() {
    this.element.addEventListener("turbo:frame-load", this.loaded)
    this.arrived()
  }

  disconnect() {
    this.element.removeEventListener("turbo:frame-load", this.loaded)
  }

  loaded = () => this.arrived(true)

  arrived(fromLoad = false) {
    if (this.element.querySelector("form")) {
      document.querySelectorAll(".edit-row__saved").forEach((mark) => mark.remove())
      if (fromLoad) this.focusField()
    } else if (fromLoad || this.element.hasAttribute("data-edit-row-saved")) {
      if (this.element.hasAttribute("data-edit-row-title")) this.retitle(this.element.dataset.editRowTitle)
      this.element.querySelector(".edit-row__button")?.focus({ preventScroll: false })
    }
  }

  focusField() {
    const target = this.element.querySelector("[autofocus], input:not([type=hidden]):not([type=search]), select, textarea, summary")
    target?.focus()
  }

  retitle(prefix) {
    const rest = document.title.includes(" - ") ? document.title.slice(document.title.lastIndexOf(" - ")) : ""
    document.title = `${prefix}${rest}`
  }
}
