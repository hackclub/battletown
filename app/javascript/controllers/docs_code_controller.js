import { Controller } from "@hotwired/stimulus"

// A block of terminal commands in the docs. Its Copy button puts the commands on the clipboard; where the clipboard is out of
// reach, the commands are selected instead, ready to copy by hand. The button does nothing without this script, so it stays
// hidden until it runs.
export default class extends Controller {
  static targets = ["code", "button"]

  connect() {
    this.buttonTarget.hidden = false
  }

  disconnect() {
    clearTimeout(this.timer)
  }

  copy() {
    const write = navigator.clipboard?.writeText(this.codeTarget.textContent) ?? Promise.reject(new Error("no clipboard"))
    write.then(() => this.say("Copied"), () => {
      const range = document.createRange()
      range.selectNodeContents(this.codeTarget)
      getSelection().removeAllRanges()
      getSelection().addRange(range)
      this.say("Selected")
    })
  }

  say(text) {
    this.buttonTarget.textContent = text
    clearTimeout(this.timer)
    this.timer = setTimeout(() => { this.buttonTarget.textContent = "Copy" }, 1500)
  }
}
