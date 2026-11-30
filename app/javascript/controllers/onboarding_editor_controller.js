import { Controller } from "@hotwired/stimulus"

// The "which editor do you use" question on the Hackatime step. The server renders every editor's steps (so without
// JavaScript they all show); with JavaScript only the chosen editor's steps are shown. The choice is not sent anywhere: it is
// remembered for this tab only, so it is still there when Hackatime sends the person back to this page.
export default class extends Controller {
  static targets = ["choice", "panel"]
  static values = { storageKey: { type: String, default: "battletown-onboarding-editor" } }

  connect() {
    this.element.classList.add("is-scripted")
    const saved = this.read()
    if (saved) this.setPicked(saved)
    this.show()
  }

  choose() {
    const picked = this.picked()
    if (picked) this.write(picked)
    this.show()
  }

  show() {
    const picked = this.picked()
    this.panelTargets.forEach((panel) => { panel.hidden = panel.dataset.editor !== picked })
  }

  // The choice is a <select> (one target) or radios (several targets).
  picked() {
    const select = this.choiceTargets.find((choice) => choice.tagName === "SELECT")
    if (select) return select.value || null
    return this.choiceTargets.find((choice) => choice.checked)?.value || null
  }

  setPicked(value) {
    this.choiceTargets.forEach((choice) => {
      if (choice.tagName === "SELECT") { if ([...choice.options].some((o) => o.value === value)) choice.value = value }
      else if (choice.value === value) choice.checked = true
    })
  }

  read() {
    try { return window.sessionStorage.getItem(this.storageKeyValue) } catch { return null }
  }

  write(value) {
    try { window.sessionStorage.setItem(this.storageKeyValue, value) } catch { /* private mode: the choice just is not remembered */ }
  }
}
