import { Controller } from "@hotwired/stimulus"

// A form that came back with an error box (projects/_errors) must not keep saying "Name can't be blank" while the name has been typed in.
// Put this on the form with data-action="input->stale-errors#fixed change->stale-errors#fixed": when the field a line is about now holds a
// value, that line goes, the red mark leaves the field, and the whole box goes when no line is left. Each line carries its field in
// data-field: "name" for the project's name, "base" for the Hackatime part. Anything it does not know about stays until the next submit,
// which is the server's word anyway.
const NAME_FIELD = "project[name]"
const PICKER_FIELDS = /^hackatime_link\[(hackatime_projects\]\[|hackatime_project\])/

export default class extends Controller {
  fixed(event) {
    const target = event.target
    if (!(target instanceof HTMLInputElement)) return
    if (target.name === NAME_FIELD) {
      if (target.value.trim() === "") return
      target.removeAttribute("aria-invalid")
      this.drop("name")
    } else if (PICKER_FIELDS.test(target.name) && this.pickerHasChoice()) {
      this.drop("base")
    }
  }

  pickerHasChoice() {
    const ticked = this.element.querySelector("input[name='hackatime_link[hackatime_projects][]']:checked")
    const typed = this.element.querySelector("input[name='hackatime_link[hackatime_project]']")
    return Boolean(ticked) || Boolean(typed && typed.value.trim() !== "")
  }

  drop(field) {
    const box = this.element.querySelector("#project-errors")
    if (!box) return
    box.querySelectorAll(`li[data-field="${field}"]`).forEach((line) => line.remove())
    if (box.querySelector("li")) return
    ;(box.closest("[data-controller~='focus-errors']") || box).remove()
  }
}
