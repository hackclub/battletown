import { Controller } from "@hotwired/stimulus"

// The landing page's prize pop-up (landing/_prize_modal, ?modal=1..3). Each prize has a native <dialog>; the invisible button laid over the prize opens it with
// showModal(), which supplies the focus trap, the inert page behind, Escape to close, and the return of focus to that button. This adds the click on the backdrop
// (a click that lands on the <dialog> itself, since the card fills the rest) and the close buttons. No state is kept and nothing is sent.
export default class extends Controller {
  open({ params: { id } }) {
    this.element.querySelector(`#${CSS.escape(id)}`)?.showModal()
  }

  close({ currentTarget }) {
    currentTarget.closest("dialog")?.close()
  }

  // The backdrop is the dialog element itself: the card inside fills what is left. A press that began inside the card and ended outside is not a click on it.
  backdrop(event) {
    if (event.target === event.currentTarget) event.currentTarget.close()
  }
}
