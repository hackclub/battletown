import { Controller } from "@hotwired/stimulus"

// Inline editing on the Snapshot tab: a field saves by itself shortly after the last keystroke and when it loses focus (no edit mode, no save
// button). Each field is a plain input or textarea with data-field naming the ship column. Saves are sent as JSON to `url` (the snapshot route), so
// the server's checks and audit log apply as for any change. A picture slot works the same way: choosing a file uploads it at once.
export default class extends Controller {
  static targets = ["status"]
  static values = { url: String, imagesUrl: String, orderUrl: String }

  queue(event) {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.save(event.target), 900)
  }

  flush(event) {
    clearTimeout(this.timer)
    this.save(event.target)
  }

  async save(input) {
    const field = input.dataset.field
    if (input.dataset.saved === input.value) return
    this.say("Saving...")
    const response = await fetch(this.urlValue, {
      method: "PATCH",
      headers: { "Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": this.token() },
      body: JSON.stringify({ ship: { [field]: input.value } })
    })
    if (response.ok) {
      input.dataset.saved = input.value
      input.removeAttribute("aria-invalid")
      this.say("Saved")
    } else {
      input.setAttribute("aria-invalid", "true")
      const body = await response.json().catch(() => ({}))
      this.say(body.error || "Could not save")
    }
  }

  upload(event) {
    const input = event.target
    if (!input.files.length) return
    this.sendFile(input.dataset.position, input.files[0])
  }

  async sendFile(position, file) {
    const data = new FormData()
    data.append(`images[${position}][file]`, file)
    this.say("Uploading...")
    const response = await fetch(this.imagesUrlValue, { method: "POST", headers: { Accept: "application/json", "X-CSRF-Token": this.token() }, body: data })
    if (response.ok) {
      this.reload()
    } else {
      const body = await response.json().catch(() => ({}))
      this.say(body.error || "Could not upload that picture")
    }
  }

  // A file dragged in from outside is added to the slot it lands on (a screenshot tile replaces its picture, the dashed tile adds one). Reordering the
  // screenshots themselves is shot_sort_controller.js.
  dragOver(event) {
    if (!event.dataTransfer.types.includes("Files")) return
    event.preventDefault()
    event.dataTransfer.dropEffect = "copy"
    event.currentTarget.classList.add("is-over")
  }

  dragLeave(event) {
    event.currentTarget.classList.remove("is-over")
  }

  drop(event) {
    const target = event.currentTarget
    target.classList.remove("is-over")
    const file = event.dataTransfer.files[0]
    if (!file) return
    event.preventDefault()
    this.sendFile(target.dataset.position, file)
  }

  // Right click on the code or demo icon: a small field to change that link. Enter or leaving the field saves it.
  editLink(event) {
    event.preventDefault()
    event.stopPropagation()
    this.closePopover()
    const icon = event.currentTarget
    const box = document.createElement("div")
    box.className = "snapshot-popover"
    const label = document.createElement("label")
    label.className = "label"
    label.textContent = icon.dataset.field === "repo_url" ? "Code link" : "Demo link"
    const input = document.createElement("input")
    input.type = "url"
    input.className = "input snapshot-inline"
    input.dataset.variant = "inline"
    input.value = icon.dataset.url || ""
    input.placeholder = "https://"
    input.dataset.field = icon.dataset.field
    input.dataset.saved = input.value
    label.append(input)
    box.append(label)
    const rect = icon.getBoundingClientRect()
    box.style.top = `${rect.bottom + 6}px`
    box.style.left = `${Math.max(8, Math.min(rect.left, window.innerWidth - 340))}px`
    document.body.append(box)
    this.popover = box
    input.focus()
    input.select()
    input.addEventListener("keydown", async (key) => {
      if (key.key === "Escape") this.closePopover()
      if (key.key === "Enter") { key.preventDefault(); await this.commitLink(input) }
    })
    input.addEventListener("blur", () => this.commitLink(input))
  }

  async commitLink(input) {
    if (this.committing || !this.popover) return
    this.committing = true
    const changed = input.dataset.saved !== input.value
    if (changed) await this.save(input)
    this.committing = false
    if (changed && input.dataset.saved === input.value) this.reload()
    else if (!changed) this.closePopover()
  }

  closePopover() {
    this.popover?.remove()
    this.popover = null
  }

  reload() {
    window.location.hash = "snapshot"
    window.location.reload()
  }

  say(text) {
    if (this.hasStatusTarget) this.statusTarget.textContent = text
  }

  token() {
    return document.querySelector("meta[name=csrf-token]")?.content || ""
  }
}
