import { Controller } from "@hotwired/stimulus"
import { enter, leave } from "controllers/ship_motion"

// One screenshot tile of the ship form. The real file input stays in the page; this shows what is in it. A saved or chosen picture has no swap button: the
// whole picture is the way to replace it (its Replace overlay shows on hover or focus, and on a phone after the first tap), and the bin removes it.
// A removed saved picture ticks its hidden "remove" box (the server drops it on the next save); a chosen file is simply cleared. Tells the form (ship-form)
// through a bubbling "ship-shot:changed" event.
export default class extends Controller {
  static targets = ["input", "remove", "img", "add", "filled"]

  connect() {
    this.saved = this.element.dataset.state === "saved"
    this.savedSrc = this.hasImgTarget ? this.imgTarget.getAttribute("src") : null
    this.outside = (event) => { if (!this.element.contains(event.target)) delete this.element.dataset.active }
    document.addEventListener("click", this.outside)
  }

  disconnect() {
    document.removeEventListener("click", this.outside)
    this.release()
  }

  get shots() { return this.element.closest("[data-types]") }

  open(event) {
    // A phone has no hover: the first tap only brings up the Replace and bin buttons.
    if (window.matchMedia("(hover: none)").matches && !this.element.dataset.active) {
      event.preventDefault()
      this.element.dataset.active = "1"
      return
    }
    this.inputTarget.click()
  }

  // The add tile is focusable (so "What's left" can take the player to it); Enter or Space opens the picker like a click does.
  openPicker(event) {
    event.preventDefault()
    this.inputTarget.click()
  }

  pick() {
    const file = this.inputTarget.files[0]
    if (!file) return
    const problem = this.problem(file)
    if (problem) {
      this.inputTarget.value = ""
      this.say(problem)
      return
    }
    this.say("")
    this.release()
    this.url = URL.createObjectURL(file)
    this.imgTarget.src = this.url
    this.imgTarget.alt = `Screenshot: ${file.name}`
    this.removeTarget.checked = false
    this.element.dataset.state = "picked"
    enter(this.filledTarget, { size: false })
    this.changed()
  }

  bin(event) {
    event.preventDefault()
    event.stopPropagation()
    if (this.leaving) return
    const had = this.element.dataset.state
    this.leaving = true
    // The picture fades out first; the tile turns back into "Add screenshot" once it is gone.
    leave(this.filledTarget, { size: false, done: () => {
      this.inputTarget.value = ""
      this.release()
      if (this.saved) this.removeTarget.checked = true
      this.element.dataset.state = "empty"
      delete this.element.dataset.active
    } }).then(() => {
      this.leaving = false
      if (had) this.changed()
      this.addTarget.focus({ preventScroll: true })
    })
  }

  // After a save: what the server holds is the truth. `image` is {url, alt} or null.
  settle(image) {
    this.release()
    this.inputTarget.value = ""
    this.removeTarget.checked = false
    this.saved = !!image
    if (image) {
      this.imgTarget.src = image.url
      this.imgTarget.alt = image.alt
      this.element.dataset.state = "saved"
    } else {
      this.element.dataset.state = "empty"
    }
  }

  release() {
    if (this.url) URL.revokeObjectURL(this.url)
    this.url = null
  }

  problem(file) {
    const types = JSON.parse(this.shots.dataset.types || "[]")
    const max = Number(this.shots.dataset.maxBytes || 0)
    if (types.length && !types.includes(file.type)) return "That file is not a PNG, JPEG, WebP or GIF picture."
    if (max && file.size > max) return `That picture is bigger than ${this.shots.dataset.maxMb} MB.`
    return ""
  }

  say(text) {
    const box = this.element.closest("[data-types]").querySelector("[data-ship-form-target='shotProblem']")
    if (!box) return
    box.textContent = text
    box.hidden = !text
  }

  changed() { this.element.dispatchEvent(new CustomEvent("ship-shot:changed", { bubbles: true })) }
}
