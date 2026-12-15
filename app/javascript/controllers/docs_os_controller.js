import { Controller } from "@hotwired/stimulus"

// The "Your computer" picker in the docs starts on the computer this is read on. Showing only that computer's steps is done
// in docs.css from the checked radio, so it works without this script (it then starts on macOS).
export default class extends Controller {
  static targets = ["choice"]

  connect() {
    const platform = (navigator.userAgentData?.platform || navigator.platform || "").toLowerCase()
    const system = platform.includes("win") ? "windows" : platform.includes("linux") ? "linux" : "macos"
    const choice = this.choiceTargets.find((input) => input.value === system)
    if (choice) choice.checked = true
  }
}
