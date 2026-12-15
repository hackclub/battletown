import { Controller } from "@hotwired/stimulus"

// The dashboard's commit step while GitHub is being asked for the player's commit (connected, repository set): once a minute, only while the tab
// is showing, it asks the server to check GitHub again (the server allows one real GitHub call per player per 55 seconds, however many tabs are open).
// When the commit has shown up it fetches the dashboard and swaps in place the next-step section and the commit pop-up's sheet (not the pop-up
// itself, so it stays open or closed as it was): no page reload, scroll stays. The swapped-in section carries a new copy of this controller only
// while a commit is still due, so polling stops once the step is done.
export default class extends Controller {
  static values = { pollUrl: String, pageUrl: String }

  connect() {
    this.timer = setInterval(() => { if (document.visibilityState === "visible") this.check() }, 60000)
  }

  disconnect() {
    clearInterval(this.timer)
  }

  async check() {
    if (this.busy) return
    this.busy = true
    try {
      const poll = await fetch(this.pollUrlValue, { headers: { Accept: "application/json" }, credentials: "same-origin" })
      if (!poll.ok || poll.redirected) return
      if (!(await poll.json()).committed) return
      await this.swap()
    } catch (_error) {
      // Offline or the server is busy: try again at the next tick.
    } finally {
      this.busy = false
    }
  }

  async swap() {
    const section = this.element.closest(".stage__next")
    if (section && section.querySelector(".project-switch[open]")) return // the projects menu is open: leave it be, the next tick swaps once it is closed
    const response = await fetch(this.pageUrlValue, { headers: { Accept: "text/html", "X-Background-Request": "1" }, credentials: "same-origin" })
    if (!response.ok || response.redirected || !section || !section.isConnected) return
    const page = new DOMParser().parseFromString(await response.text(), "text/html")
    const freshSection = page.querySelector(".stage__next")
    const sheet = document.querySelector("#commit-dialog .settings-sheet")
    const freshSheet = page.querySelector("#commit-dialog .settings-sheet")
    if (sheet && freshSheet) sheet.replaceWith(document.importNode(freshSheet, true))
    if (freshSection) section.replaceWith(document.importNode(freshSection, true))
  }
}
