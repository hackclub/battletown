import { Controller } from "@hotwired/stimulus"

// The variants on an admin message form: add a variant or a button (copied from a <template>, with a fresh number in place of NEW_VARIANT / NEW_BUTTON so
// every field name is unique), and remove one. A variant that is already saved is hidden and marked for removal (its _destroy field is set to 1) so the
// server deletes it on save; one that was only added in this page is simply taken out.
export default class extends Controller {
  static targets = ["list", "variantTemplate", "buttonTemplate"]

  addVariant() {
    const html = this.variantTemplateTarget.innerHTML.replaceAll("NEW_VARIANT", this.freshNumber())
    this.listTarget.insertAdjacentHTML("beforeend", html)
    this.#announce()
  }

  addButton(event) {
    const variant = event.currentTarget.closest("[data-message-variants-target='variant']")
    const buttons = variant.querySelector("[data-message-variants-target='buttons']")
    if (buttons.querySelectorAll("[data-message-variants-target='button']").length >= 4) return

    const number = event.currentTarget.dataset.variantIndex
    const html = this.buttonTemplateTarget.innerHTML.replaceAll("NEW_VARIANT", number).replaceAll("NEW_BUTTON", this.freshNumber())
    buttons.insertAdjacentHTML("beforeend", html)
    this.#announce()
  }

  removeButton(event) {
    event.currentTarget.closest("[data-message-variants-target='button']").remove()
    this.#announce()
  }

  removeVariant(event) {
    const variant = event.currentTarget.closest("[data-message-variants-target='variant']")
    const destroy = variant.querySelector("[data-message-variants-target='destroy']")
    const saved = variant.querySelector("input[name$='[id]']")
    if (saved) {
      destroy.value = "1"
      variant.hidden = true
      variant.querySelectorAll("[required]").forEach((field) => field.removeAttribute("required"))
    } else {
      variant.remove()
    }
    this.#announce()
  }

  freshNumber() {
    this.counter = (this.counter || 0) + 1
    return `${Date.now()}${this.counter}`
  }

  // The form's own input listener does not hear a field that was added or removed, so tell it the form changed (the preview refreshes).
  #announce() {
    this.element.closest("form")?.dispatchEvent(new Event("change", { bubbles: true }))
  }
}
