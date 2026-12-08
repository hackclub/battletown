import { Controller } from "@hotwired/stimulus"

// A screenshot slot on the ship form and on a ship's "Add a screenshot" form (views/ships/_shot_picker). The real <input type="file"> stays in the
// page, hidden from sight but still focusable and labelled, so the keyboard, a screen reader and a browser without JavaScript all work; this
// only adds a preview of the chosen picture (its thumbnail, the file name, Change and Remove), a message when the type or size is outside the
// limits, and drag and drop onto the slot. The server checks every file again and decides.
// A chosen file is read in the browser as a data: URL, which the content security policy allows for images (a blob: URL it does not).
export default class extends Controller {
  static targets = ["input", "zone", "chosen", "preview", "name", "size", "problem", "status", "serverError"]
  static values = { types: Array, maxBytes: Number, maxMb: String }

  connect() {
    this.element.classList.add("shot-picker--ready")
    this.reads = 0
    if (this.inputTarget.files.length > 0) this.show(this.inputTarget.files[0])
  }

  open() { this.inputTarget.click() }

  pick() {
    const file = this.inputTarget.files[0]
    if (!file) return this.clear()
    const problem = this.check(file)
    if (problem) {
      this.inputTarget.value = ""
      this.clear()
      return this.complain(problem)
    }
    this.show(file)
  }

  remove() {
    this.inputTarget.value = ""
    this.clear()
    this.inputTarget.focus()
  }

  dragOver(event) {
    if (!event.dataTransfer || !Array.from(event.dataTransfer.types).includes("Files")) return
    event.preventDefault()
    this.element.classList.add("is-dragging")
  }

  dragLeave(event) {
    if (!this.element.contains(event.relatedTarget)) this.element.classList.remove("is-dragging")
  }

  drop(event) {
    if (!event.dataTransfer || event.dataTransfer.files.length === 0) return
    event.preventDefault()
    this.element.classList.remove("is-dragging")
    // One file for this slot (the first); the rest are ignored rather than guessed into other slots.
    const transfer = new DataTransfer()
    transfer.items.add(event.dataTransfer.files[0])
    this.inputTarget.files = transfer.files
    this.pick()
  }

  check(file) {
    if (!this.typesValue.includes(file.type)) return `${file.name} is not a PNG, JPEG, WebP or GIF picture. Choose another one.`
    if (file.size > this.maxBytesValue) return `${file.name} is too big. Each screenshot can be up to ${this.maxMbValue} MB.`
    return null
  }

  show(file) {
    this.problemTarget.hidden = true
    this.problemTarget.textContent = ""
    this.serverErrorTargets.forEach((node) => node.remove())
    this.setInvalid(false)
    this.nameTarget.textContent = file.name
    this.sizeTarget.textContent = this.readable(file.size)
    const token = ++this.reads
    const reader = new FileReader()
    reader.onload = () => {
      if (token !== this.reads) return // another file was chosen while this one was read
      this.previewTarget.src = reader.result
      this.chosenTarget.hidden = false
      this.zoneTarget.hidden = true
      this.statusTarget.textContent = `${file.name} chosen.`
    }
    reader.readAsDataURL(file)
  }

  clear() {
    this.reads++
    this.previewTarget.removeAttribute("src")
    this.chosenTarget.hidden = true
    this.zoneTarget.hidden = false
    this.statusTarget.textContent = ""
  }

  complain(message) {
    this.problemTarget.textContent = message
    this.problemTarget.hidden = false
    this.setInvalid(true)
  }

  // aria-invalid goes on the input; a new choice also retires the server's message, which was about the files that were lost.
  setInvalid(invalid) {
    if (invalid) this.inputTarget.setAttribute("aria-invalid", "true")
    else this.inputTarget.removeAttribute("aria-invalid")
    this.element.classList.toggle("is-invalid", invalid)
  }

  readable(bytes) {
    return bytes >= 1_000_000 ? `${(bytes / 1_000_000).toFixed(1)} MB` : `${Math.max(1, Math.round(bytes / 1000))} KB`
  }
}
