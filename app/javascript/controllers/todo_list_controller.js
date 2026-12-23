import { Controller } from "@hotwired/stimulus"

// A to-do list in place of one big textarea: a row for each to-do, kept in the textarea (the field that is submitted, one to-do per line) as you type.
// Without JS the textarea stays and works on its own. Enter adds a row below, Backspace in an empty row removes it, pasting lines splits them into rows.
// A row is a textarea that wraps and grows with its text (controllers/autogrow_controller.js); Shift+Enter breaks a line inside it. In the field that
// break is U+2028 (a newline there starts the next to-do), and Ships::RequestChanges turns it back into a newline.
const BREAK = "\u2028"

export default class extends Controller {
  static targets = ["field", "list", "rows", "template"]
  static values = { max: { type: Number, default: 20 }, active: { type: Boolean, default: true } }

  connect() {
    this.onLoad = () => this.load()
    this.onMode = (event) => { this.activeValue = event.detail.on }
    this.element.addEventListener("todo-list:load", this.onLoad)
    this.element.addEventListener("todo-list:mode", this.onMode)
    this.activeValueChanged()
    this.element.dispatchEvent(new CustomEvent("todo-list:ready")) // a parent that connected first (review-checklist) answers with the state it has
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

  // The to-dos in the textarea, each with "\n" for a break inside it.
  lines() { return this.fieldTarget.value.split("\n").map((line) => this.tidy(line.replace(/^\s*(?:[-*\u2022]|\d{1,2}[.)])\s+/, "").replaceAll(BREAK, "\n"))).filter(Boolean) }

  // A to-do's text without blank lines at either end or inside (a run of them is one break), each line trimmed.
  tidy(text) { return text.split(/\r?\n/).map((line) => line.trim()).filter(Boolean).join("\n") }

  // What the textarea holds for a to-do: its breaks as U+2028, so the one-to-do-per-line rule holds.
  wire(text) { return text.replaceAll("\n", BREAK) }

  // Rows from the textarea's lines, unless they already say the same (so typing never rebuilds the row you are in).
  load() {
    if (!this.activeValue) return
    const lines = this.lines().filter((line, index, all) => all.findIndex((other) => other.toLowerCase() === line.toLowerCase()) === index)
    if (this.hasRowsTarget && this.rowsTarget.children.length && this.values().join("\n") === lines.join("\n")) return
    // Patched in place: a row that is already there keeps its node (and focus), only its text changes; rows are added or dropped at the end.
    const want = lines.length ? lines : [""]
    const have = this.inputs()
    want.forEach((text, index) => { if (have[index]) { if (have[index].value !== text) have[index].value = text } else this.build(text) })
    have.slice(want.length).forEach((input) => input.closest(".todo-list__row").remove())
    const label = this.element.querySelector(`label[for="${this.fieldTarget.id}"]`)
    if (label) label.htmlFor = this.inputs()[0].id = `${this.fieldTarget.id}-row-0`
    this.refresh(false)
    this.fit()
  }

  values() { return this.inputs().map((input) => this.tidy(input.value)).filter(Boolean) }

  inputs() { return [...this.rowsTarget.querySelectorAll("textarea")] }

  build(text = "", before = null) {
    const row = this.templateTarget.content.firstElementChild.cloneNode(true)
    const input = row.querySelector("textarea")
    input.value = text
    this.rowsTarget.insertBefore(row, before)
    return input
  }

  // The rows grow to their text: the page's autogrow controller measures them again (a row that was hidden, or whose text was set here, has no height yet).
  fit() { this.element.dispatchEvent(new CustomEvent("autogrow:refresh", { bubbles: true })) }

  // Keep the textarea in step, and the add button honest about the cap.
  refresh(notify = true) {
    const text = this.values().map((value) => this.wire(value)).join("\n")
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
    const index = inputs.indexOf(row.querySelector("textarea"))
    if (inputs.length === 1) { inputs[0].value = ""; inputs[0].focus(); this.refresh(); return this.fit() }
    row.remove()
    this.inputs()[Math.max(0, index - 1)].focus()
    this.refresh()
  }

  input() { this.refresh() }

  keydown(event) {
    const input = event.target
    if (event.isComposing) return // Enter or Backspace that belongs to an input method (the candidate list) is not ours
    if (event.key === "Escape") {
      // Leave the row. The page's own Escape handlers (the outcome menu, a pop-up) are not for this.
      event.preventDefault()
      event.stopPropagation()
      input.blur()
    } else if (event.key === "Enter") {
      if (event.shiftKey) return // Shift+Enter is the textarea's own line break, inside this to-do
      event.preventDefault()
      if (input.value.trim() === "") return
      if (this.inputs().length >= this.maxValue) return
      this.build("", input.closest(".todo-list__row").nextElementSibling).focus()
      this.refresh()
    } else if (event.key === "Backspace" && input.value === "" && this.inputs().length > 1) {
      event.preventDefault()
      const inputs = this.inputs()
      const previous = inputs[Math.max(0, inputs.indexOf(input) - 1)]
      previous.focus() // the empty row's blur may already take it away, so it goes second (removing a row a handler has removed is an error)
      input.closest(".todo-list__row")?.remove()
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
    this.fit()
  }
}
