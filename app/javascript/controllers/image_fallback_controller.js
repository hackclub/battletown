import { Controller } from "@hotwired/stimulus"

// A picture from another site (the GitHub avatar in Settings) that sits over a generated stand-in: when it fails to load, it is hidden so the stand-in
// shows instead of the browser's broken-image icon. It also covers a picture that failed before this connected (the browser has already given up).
export default class extends Controller {
  static targets = [ "image" ]

  connect() {
    if (this.imageTargets.some((image) => image.complete && image.naturalWidth === 0)) this.hide()
  }

  hide() {
    this.imageTargets.forEach((image) => { image.hidden = true })
  }
}
