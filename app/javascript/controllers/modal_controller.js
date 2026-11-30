import { Controller } from "@hotwired/stimulus"

// The "Add a project" / "Link a Hackatime project" modal (app/views/projects/_modal.html.erb): a native <dialog> with one Turbo Frame.
//
// A link with data-turbo-frame="new_project" loads that page's frame into the dialog (Turbo does that part) and this controller opens
// the dialog the moment it is clicked, so the person sees it at once with "Loading..." while the page behind the link answers. The link
// keeps its real href, so without JavaScript it simply opens the same form as a page.
//
// What <dialog>.showModal() gives for free: the page behind goes inert, focus stays inside, Escape closes it and focus goes back to the
// button that opened it. This controller adds: a click on the backdrop closes it (not a drag that began inside the form), the frame is
// emptied on close so the next open starts fresh, the dialog is closed and emptied before Turbo caches the page (so the back button never
// shows a stale open modal), and a successful save (which redirects to a page with no such frame) becomes a normal full visit.
const FRAME_ID = "new_project"

export default class extends Controller {
  connect() {
    this.frame = this.element.querySelector(`turbo-frame#${FRAME_ID}`)
    this.placeholder = this.frame.innerHTML
    this.pressedOnBackdrop = false
    this.element.addEventListener("pointerdown", (event) => { this.pressedOnBackdrop = event.target === this.element })
  }

  // Bound to every click on the document: only a plain click on a link aimed at the modal's frame opens the dialog.
  open(event) {
    const link = event.target instanceof Element ? event.target.closest(`a[data-turbo-frame="${FRAME_ID}"]`) : null
    if (!link || event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
    if (!this.element.open) this.element.showModal()
  }

  // A click that lands on the <dialog> itself is a click on its backdrop (the form fills the rest of the dialog).
  backdrop(event) {
    if (event.target === this.element && this.pressedOnBackdrop) this.element.close()
    this.pressedOnBackdrop = false
  }

  // The "Cancel" link inside the form: close instead of navigating (as a page it is just a link).
  close(event) {
    event.preventDefault()
    this.element.close()
  }

  closed() {
    this.empty()
  }

  // turbo:before-cache: never let Turbo snapshot an open modal.
  reset() {
    if (this.element.open) this.element.close()
    this.empty()
  }

  // A saved project redirects to the dashboard (or the projects page), which has no such frame: Turbo reports the frame as missing.
  // That is the success signal, so go there for real. A fresh visit (not the frame's copy of the page), so it has the normal layout.
  visit(event) {
    if (event.target !== this.frame) return
    event.preventDefault()
    event.detail.visit(event.detail.response.url)
  }

  empty() {
    this.frame.removeAttribute("src")
    this.frame.innerHTML = this.placeholder
  }
}
