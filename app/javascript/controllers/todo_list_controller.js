import { Controller } from "@hotwired/stimulus"

// A to-do list in place of one big textarea: a row for each to-do, kept in the textarea (the field that is submitted, one to-do per line) as you type.
// Without JS the textarea stays and works on its own. Enter adds a row below, Backspace in an empty row removes it, pasting lines splits them into rows.
export default class extends Controller {
  static targets = ["field", "list", "rows", "template"]
  static values = { max: { type: Number, default: 20 }, active: { type: Boolean, default: true } }

  connect() {
    this.onLoad = () => this.load()
    this.onMode = (event) => { this.activeValue = event.detail.on }
    this.element.addEventListener("todo-list:load", this.onLoad)
    this.element.addEventListener("todo-list:mode", this.onMode)
    this.activeValueChanged()
  }

  disconnect() {
    this.element.removeEventListener("todo-list:load", this.onLoad)
    this.element.removeEventListener("todo-list:mode", this.onMode)
  }

  // On: the rows replace the textarea. Off (the reviewer picked another outcome that wants prose): the textarea is back.
  activeValueChanged() {
    this.fieldTarget.hidden = this.activeValue
    this.listTarget.hidden = !this.activeValue
    if (this.activeValue) this.load()
  }

  lines() { return this.fieldTarget.value.split("\n").map((line) => line.replace(/^\s*(?:[-*\u2022]|\d{1,2}[.)])\s+/, "").trim()).filter(Boolean) }

  // Rows from the textarea's lines, unless they already say the same (so typing never rebuilds the row you are in).
  load() {
    if (!this.activeValue) return
    const lines = this.lines().filter((line, index, all) => all.findIndex((other) => other.toLowerCase() === line.toLowerCase()) === index)
    if (this.hasRowsTarget && this.rowsTarget.children.length && this.values().join("\n") === lines.join("\n")) return
    this.rowsTarget.replaceChildren()
    ;(lines.length ? lines : [""]).forEach((text) => this.build(text))
    const label = this.element.querySelector(`label[for="${this.fieldTarget.id}"]`)
    if (label) label.htmlFor = this.inputs()[0].id = `${this.fieldTarget.id}-row-0`
    this.refresh(false)
  }

  values() { return this.inputs().map((input) => input.value.trim()).filter(Boolean) }

  inputs() { return [...this.rowsTarget.querySelectorAll("input")] }

  build(text = "", before = null) {
    const row = this.templateTarget.content.firstElementChild.cloneNode(true)
    const input = row.querySelector("input")
    input.value = text
    this.rowsTarget.insertBefore(row, before)
    return input
  }

  // Keep the textarea in step, and the add button honest about the cap.
  refresh(notify = true) {
    const text = this.values().join("\n")
    if (this.fieldTarget.value !== text) {
      this.fieldTarget.value = text
      if (notify) this.fieldTarget.dispatchEvent(new Event("input", { bubbles: true }))
    }
    this.element.querySelector("[data-todo-list-add]").disabled = this.inputs().length >= this.maxValue
  }

  add() {
    const empty = this.inputs().find((input) => input.value.trim() === "")
    if (empty) return empty.focus() // one empty row at a time
    if (this.inputs().length >= this.maxValue) return
    this.build().focus()
    this.refresh()
  }

  remove(event) {
    const row = event.currentTarget.closest(".todo-list__row")
    const inputs = this.inputs()
    const index = inputs.indexOf(row.querySelector("input"))
    if (inputs.length === 1) { inputs[0].value = ""; inputs[0].focus(); return this.refresh() }
    row.remove()
    this.inputs()[Math.max(0, index - 1)].focus()
    this.refresh()
  }

  input() { this.refresh() }

  keydown(event) {
    const input = event.target
    if (event.key === "Escape") {
      // Leave the row. The page's own Escape handlers (the outcome menu, a pop-up) are not for this.
      event.preventDefault()
      event.stopPropagation()
      input.blur()
    } else if (event.key === "Enter") {
      event.preventDefault()
      if (input.value.trim() === "") return
      if (this.inputs().length >= this.maxValue) return
      this.build("", input.closest(".todo-list__row").nextElementSibling).focus()
      this.refresh()
    } else if (event.key === "Backspace" && input.value === "" && this.inputs().length > 1) {
      event.preventDefault()
      const inputs = this.inputs()
      const previous = inputs[Math.max(0, inputs.indexOf(input) - 1)]
      input.closest(".todo-list__row").remove()
      previous.focus()
      this.refresh()
    }
  }

  // An empty row that loses focus goes, except the last one left (it stays as the box to type into). Moving to this list's own buttons keeps it,
  // so a click on "Add a to-do" or the x still lands where it was aimed.
  blur(event) {
    const input = event.target
    if (input.value.trim() !== "" && this.duplicate(input)) {
      input.closest(".todo-list__row").remove()
      return this.refresh()
    }
    if (input.value.trim() !== "" || this.inputs().length < 2) return
    if (event.relatedTarget?.closest?.(".todo-list__remove, [data-todo-list-add]")) return
    input.closest(".todo-list__row").remove()
    this.refresh()
  }

  // The same to-do as a row above it (trimmed, any case, old [words](address) markup read as its words): the second is dropped, the first stays.
  duplicate(input) {
    const key = (text) => text.replace(/\[([^\[\]]*)\]\([^()]*\)/g, "$1").replace(/\s+/g, " ").trim().toLowerCase()
    const inputs = this.inputs()
    return inputs.slice(0, inputs.indexOf(input)).some((other) => key(other.value) === key(input.value))
  }

  paste(event) {
    const lines = event.clipboardData.getData("text").split(/\r?\n/).map((line) => line.trim()).filter(Boolean)
    if (lines.length < 2) return
    event.preventDefault()
    const input = event.target
    const row = input.closest(".todo-list__row")
    input.value = (input.value.slice(0, input.selectionStart) + lines[0] + input.value.slice(input.selectionEnd)).trim()
    let last = input
    lines.slice(1).forEach((text) => {
      if (this.inputs().length < this.maxValue) last = this.build(text, last.closest(".todo-list__row").nextElementSibling)
    })
    last.focus()
    this.refresh()
  }
}
