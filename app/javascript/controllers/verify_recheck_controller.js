import { Controller } from "@hotwired/stimulus"

// The "Locked until you verify your identity" line (app/views/shared/_verified_refresh.html.erb). Verification is only read when someone signs in,
// so once they have opened Hack Club's verify page from the line and come back to this tab, the normal sign-in runs once by itself and returns
// them here: no button. Nothing happens until the line was clicked, and a tab that was never left does not loop.
export default class extends Controller {
  static targets = [ "form" ]

  connect() {
    this.left = false
    this.onVisible = () => {
      if (document.visibilityState === "hidden") this.left = true
      else if (this.left && this.opened_) this.recheck()
    }
    document.addEventListener("visibilitychange", this.onVisible)
  }

  disconnect() {
    document.removeEventListener("visibilitychange", this.onVisible)
  }

  opened() {
    this.opened_ = true
  }

  recheck() {
    this.opened_ = false
    this.left = false
    this.formTarget.querySelector("form")?.requestSubmit()
  }
}
