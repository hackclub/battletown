import { Controller } from "@hotwired/stimulus"

// "Set active" / "Active" on a quest row (dashboard/_quest_row). The button's own form posts to ActiveQuestsController; here the post is sent with
// fetch instead so the page does not reload, and the row the server answers with (the same row in its new state, or with the reason a change was
// refused) replaces every copy of that row on the page (the stage and the pop-up sheet each hold one). Without JavaScript the form posts normally.
export default class extends Controller {
  async submit(event) {
    event.preventDefault()
    const form = event.target
    // A held quest (window closed) asks before it is turned off; Turbo's data-turbo-confirm would do it for a plain post, but this handler sends the fetch itself.
    if (form.dataset.turboConfirm && !window.confirm(form.dataset.turboConfirm)) return
    const questId = this.element.dataset.questRow
    const button = form.querySelector("button")
    if (button) button.disabled = true
    let html
    try {
      const response = await fetch(form.action, { method: "POST", body: new FormData(form), headers: { "X-Quest-Row": "1", "Accept": "text/html", "X-Requested-With": "XMLHttpRequest" }, credentials: "same-origin" })
      if (response.status >= 500 || response.status === 401 || response.status === 404) throw new Error("failed")
      html = await response.text()
    } catch {
      form.submit() // let the plain form do it (and show whatever the server says)
      return
    }
    const template = document.createElement("template")
    template.innerHTML = html.trim()
    const [fresh, ...others] = template.content.children
    const dialogOpen = this.element.closest("dialog")
    // Turning an active row off: the stripes sweep back out (200ms, quests.css) before the plain row replaces it.
    const leaving = [...document.querySelectorAll(`[data-quest-row="${questId}"]`)].filter((row) => row.classList.contains("quest-row--active") && !fresh.classList.contains("quest-row--active"))
    if (leaving.length && !window.matchMedia("(prefers-reduced-motion: reduce)").matches) {
      leaving.forEach((row) => row.classList.add("quest-row--leaving"))
      await new Promise((resolve) => setTimeout(resolve, 200))
    }
    document.querySelectorAll(`[data-quest-row="${questId}"]`).forEach((row) => {
      const copy = fresh.cloneNode(true)
      row.replaceWith(copy)
      if (copy.classList.contains("quest-row--active")) { // setting it active: the stripes sweep in from the left (350ms, quests.css); the class is dropped once it has played
        copy.classList.add("quest-row--just-set")
        setTimeout(() => copy.classList.remove("quest-row--just-set"), 700)
      }
    })
    // A swap (one active quest per difficulty) also answers with the row it dropped: back to plain, or gone when it was a held one.
    others.forEach((other) => {
      document.querySelectorAll(`[data-quest-row="${other.dataset.questRow}"]`).forEach((row) => {
        if (other.hasAttribute("data-quest-gone")) row.remove()
        else row.replaceWith(other.cloneNode(true))
      })
    })
    this.refreshCount()
    const focusRoot = dialogOpen ? document.querySelector("dialog[open]") : document
    focusRoot?.querySelector(`[data-quest-row="${questId}"] .quest-row__btn`)?.focus()
  }

  refreshCount() {
    const count = document.querySelectorAll(".stage__quest-rows .quest-row--active").length
    document.querySelectorAll("[data-quest-count]").forEach((badge) => {
      badge.textContent = count
      badge.hidden = count === 0
    })
  }
}
