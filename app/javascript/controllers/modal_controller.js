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
// The same controller drives the Settings pop-up (settings/_dialog, frame "settings"): data-modal-frame-value names the frame, data-modal-return-focus-value
// gives focus back to the gear when it closes (the Settings link that opened it is inside a menu that has closed by then), data-modal-discard-message-value
// words the question, and a #section on the link that opened it (/settings#profile) is scrolled into view once the frame has loaded.
// The "Your orders" pop-up (orders/_dialog, frame "orders") is the same again, and can also be opened by an address: data-modal-open-param-value names a
// parameter (?orders=1) that opens it by itself on load, with data-modal-src-value loaded into the frame. Closing it takes the parameter out of the address
// (history.replaceState), so a reload or a later visit to the same entry does not open it again; leaving the page with it open keeps it, so Back comes back to it.
// Opened that way it clears the page's toasts too (the pop-up shows the redirect's message itself, a "note" target that goes when it closes). When something inside
// it changed what the page behind shows (a "changed" target: a cancelled order gave coins back), closing it refreshes that page in place: a Turbo "replace"
// visit of the same address (a page refresh to Turbo: no cached copy shown first), with the scroll kept, then focus goes back to the gear. The change is
// remembered by the controller (this.stale) as soon as the marker arrives, so a later render without it (a refused cancel) does not forget it, and a cancel
// whose answer arrives after the pop-up was closed refreshes the page right then.
// Preloading (data-modal-preload-value, the Settings and "Your orders" pop-ups only; every other pop-up is untouched): so the pop-up opens with its content
// already there, the frame fetches data-modal-src-value in the background, hidden in the closed dialog, AFTER the page has loaded (the window's load
// event, then a pause and an idle moment: never part of the page's own load), at low priority, once per page view, and again only when the person
// reaches for the gear (the pointer over the account menu, a click on its button) and the copy is gone (emptied on close) or older than
// PRELOAD_MAX_AGE. Not on Save-Data or 2G connections, not when the menu has no link to the pop-up, never while the frame is busy, not for
// PRELOAD_RETRY_AFTER after one failed, and not again in this page view after PRELOAD_MAX_FAILURES (a click still loads it). The request is
// marked as a prefetch (X-Sec-Purpose, like Turbo's own hover prefetch) and both endpoints only read, so nothing is counted or changed. The copy lives
// only in the DOM: never in storage, and it is emptied before Turbo caches the page. A click then opens the dialog over the copy (the click is kept
// from Turbo, so the frame is not fetched again); a copy still on its way arrives in the open dialog; a stale copy is thrown away first, so an
// out-of-date list (an order shown as active after it was cancelled elsewhere) is never shown: that click loads the frame exactly as before.
// Two more kindnesses: opening it clears the page's toast (an old "Space Slug added." behind a new form reads as if something
// was just added), and Escape or a click on the backdrop asks first when the person has typed or ticked something, so a slip of a key does
// not throw the form away. The Cancel link is a clear "no", so it never asks.
const DEFAULT_FRAME_ID = "new_project"
const SOLID = ".item-sheet__panel, .item-sheet__image, .item-sheet__emoji, .sticker-art__img, .item-tag, .shop-sheet, .shop-sheet__close"
const PRELOAD_DELAY = 1500 // after the load event, before asking for an idle moment
const PRELOAD_MAX_AGE = 60000 // a preloaded copy older than this is fetched again (on the next reach for the gear) or thrown away on open
const PRELOAD_GIVE_UP = 15000 // a preload still not back after this no longer counts as on its way
const PRELOAD_RETRY_AFTER = 30000 // after a failed preload, reaching for the gear does not ask again for this long
const PRELOAD_MAX_FAILURES = 3 // failed preloads in one page view before it stops preloading (a click still loads the frame)
const ACCOUNT_MENU = "details.account-menu"

export default class extends Controller {
  static values = {
    autoOpen: Boolean, remember: String, seeThrough: Boolean,
    frame: { type: String, default: DEFAULT_FRAME_ID },
    returnFocus: String,
    openParam: String, src: String, preload: Boolean,
    discardMessage: { type: String, default: "Close this and lose what you typed?" }
  }
  static targets = [ "dismiss", "note", "changed" ]

  connect() {
    this.frame = this.element.querySelector(`turbo-frame#${this.frameValue}`)
    this.placeholder = this.frame?.innerHTML
    this.chosen = false
    if (this.autoOpenValue && !this.element.open && !this.putAway()) this.element.showModal()
    if (this.askedForByAddress() && !this.element.open && this.frame && !document.documentElement.hasAttribute("data-turbo-preview")) {
      this.frame.src = this.srcValue
      window.dispatchEvent(new CustomEvent("toasts:dismiss")) // the redirect's message is in the pop-up (a note target), not a toast behind it
      this.element.showModal()
    }
    this.pressedOnBackdrop = false
    this.element.addEventListener("pointerdown", (event) => { this.pressedOnBackdrop = this.onBackdrop(event.target) })
    if (this.preloadValue) this.schedulePreload()
  }

  disconnect() {
    this.stale = false
  }

  // Something inside the pop-up changed what the page behind shows (orders/index: a cancel went through). Kept until the page behind is refreshed.
  changedTargetConnected() {
    this.stale = true
  }

  // Bound to every click on the document: only a plain click on a link aimed at the modal's frame opens the dialog.
  open(event) {
    const link = event.target instanceof Element ? event.target.closest(`a[data-turbo-frame="${this.frameValue}"]`) : null
    if (!this.frame || !link || event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
    if (this.element.open) return
    this.section = link.hash.slice(1) // Turbo drops the #section from the frame's address, so it is kept here for loaded()
    const preloaded = this.preloadValue && this.usePreloaded(event)
    window.dispatchEvent(new CustomEvent("toasts:dismiss")) // the page's toast (see toasts_controller)
    this.element.showModal()
    if (preloaded === "ready") this.showSection()
  }

  // --- Preloading (data-modal-preload-value; see the comment at the top) ---

  // Once per page view, after the page's own load: the load event, a pause, then an idle moment (or a timer where there is no requestIdleCallback).
  schedulePreload() {
    if (!this.frame || !this.srcValue || this.frame.hasAttribute("src") || this.preloadScheduled) return
    if (document.documentElement.hasAttribute("data-turbo-preview") || this.saveData()) return
    this.preloadScheduled = true
    const idle = () => (window.requestIdleCallback ? window.requestIdleCallback(() => this.preload(), { timeout: 3000 }) : this.preload())
    const later = () => setTimeout(idle, PRELOAD_DELAY)
    if (document.readyState === "complete") later()
    else window.addEventListener("load", later, { once: true })
  }

  // The person asked the browser to save data, or the connection is very slow: nothing is fetched before they ask for it.
  saveData() {
    const connection = navigator.connection
    return Boolean(connection && (connection.saveData || /(^|-)2g$/.test(connection.effectiveType || "")))
  }

  // pointerover / click on the document: the person is reaching for the gear, so a copy that is gone or old is fetched now, before the menu item is chosen.
  intent(event) {
    if (!this.preloadValue || !(event.target instanceof Element) || !event.target.closest(ACCOUNT_MENU)) return
    if (this.preloadScheduled && document.readyState === "complete") this.preload() // never before the page's own load is over
  }

  // Fetches the frame's content into the closed dialog. Skipped when there is a fresh copy or one on its way, when the dialog is open or the frame is
  // busy (a cancel still on its way), when the page left, and when the menu has no link to this pop-up (no order yet: nothing to preload).
  preload() {
    if (!this.frame || !this.element.isConnected || this.element.open || this.leaving || this.stale || this.refreshing) return
    if (this.preloadState() !== "none" || this.frame.hasAttribute("busy") || this.saveData()) return
    if (this.preloadFailures >= PRELOAD_MAX_FAILURES || Date.now() - (this.preloadFailedAt || 0) < PRELOAD_RETRY_AFTER) return
    if (!document.querySelector(`a[data-turbo-frame="${this.frameValue}"]`)) return
    this.empty() // an old copy goes first, so it can never be what a click shows
    this.preloading = Date.now()
    this.frame.src = this.srcValue
  }

  // "ready" (a fresh copy is in the frame), "loading" (one is on its way) or "none".
  preloadState() {
    if (this.preloading && Date.now() - this.preloading < PRELOAD_GIVE_UP) return "loading"
    if (this.preloadedAt && Date.now() - this.preloadedAt < PRELOAD_MAX_AGE) return "ready"
    return "none"
  }

  // The click that opens the pop-up: with a fresh copy (or one on its way) Turbo is kept from fetching the frame again; anything older is thrown away
  // first, so the click loads the frame as it always did.
  usePreloaded(event) {
    const state = this.preloadState()
    if (state === "none") {
      if (this.preloadedAt || this.preloading) this.empty()
      return state
    }
    event.preventDefault() // Turbo follows only clicks nobody prevented: the frame keeps the copy
    if (state === "ready") this.frameLoaded = true
    return state
  }

  // The #section the link pointed at (/settings#profile), for a copy that was already there when the pop-up opened.
  showSection() {
    const id = this.section
    this.section = null
    if (id) this.frame.querySelector(`#${CSS.escape(id)}`)?.scrollIntoView({ block: "start" })
  }

  // turbo:before-fetch-request on the frame: the preload asks at low priority and says it is a prefetch (the server counts nothing for it).
  markPreload(event) {
    if (!this.preloading || event.target !== this.frame) return
    event.detail.fetchOptions.priority = "low"
    event.detail.fetchOptions.headers["X-Sec-Purpose"] = "prefetch"
  }

  // turbo:fetch-request-error on the frame (offline, a dropped connection): the preload is given up, and a click loads the frame as before.
  preloadFailed(event) {
    if (this.preloading && event.target === this.frame && !this.element.open) this.preloadGaveUp()
  }

  // turbo:before-fetch-response on the frame: a preload answered with an error (a 429, a 500, an error page that asks Turbo for a full page visit) or
  // a redirect (signed out in another tab: the sign-in page) is not handled by Turbo at all, so a background request can never move the page; it is
  // counted as failed. The frame's own answer is never a redirect. An open pop-up's load (a click during the preload) goes on as before.
  preloadAnswered(event) {
    const response = event.detail.fetchResponse
    if (!this.preloading || event.target !== this.frame || this.element.open) return
    if (response.succeeded && !response.redirected) return
    event.preventDefault()
    this.preloadGaveUp()
  }

  // A preload that failed (a dropped connection, an error page, a sign-in redirect): the copy is dropped and the failure counted, so a pointer
  // moving over the menu does not ask again and again: nothing for PRELOAD_RETRY_AFTER, and nothing more this page view after PRELOAD_MAX_FAILURES.
  // A click on the menu item never preloads: it loads the frame exactly as before, whatever failed here.
  preloadGaveUp() {
    this.empty()
    this.preloadFailures = (this.preloadFailures || 0) + 1
    this.preloadFailedAt = Date.now()
  }

  // turbo:before-prefetch on the document: Turbo's own hover prefetch of the menu item is not needed while the copy is there or on its way.
  skipPrefetch(event) {
    if (!this.preloadValue || !(event.target instanceof Element) || !event.target.matches(`a[data-turbo-frame="${this.frameValue}"]`)) return
    if (this.preloadState() !== "none") event.preventDefault()
  }

  // pageshow on the window: a page brought back from the browser's back-forward cache keeps its DOM, so its copy counts as old.
  pageShown(event) {
    if (event.persisted && this.preloadedAt) this.preloadedAt = 1 // still a copy (thrown away on open), but never fresh
  }

  // A click that lands on the <dialog> itself is a click on its backdrop (the form fills the rest of the dialog).
  backdrop(event) {
    if (this.onBackdrop(event.target) && this.pressedOnBackdrop && this.confirmDiscard()) this.element.close()
    this.pressedOnBackdrop = false
  }

  // The item pop-up is see-through (data-modal-see-through-value): its wrappers fill the dialog, so a click on empty space beside or above the
  // visible parts lands on them, not on the dialog. Only the parts listed in SOLID (photo or stickers, stage panel, tag, card, close button) count as the pop-up.
  onBackdrop(target) {
    if (target === this.element) return true
    if (!this.seeThroughValue || !(target instanceof Element)) return false
    return !target.closest(SOLID)
  }

  // The dialog's own "cancel" (Escape, or the browser's light dismiss): stays open when the person says they want to keep what they typed.
  cancel(event) {
    if (!this.confirmDiscard()) event.preventDefault()
  }

  // Something in the form differs from how it arrived: a typed or changed text field, a ticked or unticked project.
  dirty() {
    if (!this.frame) return false
    return Array.from(this.frame.querySelectorAll("input, textarea")).some((field) => {
      if (field.type === "hidden" || field.type === "search" || field.hasAttribute("data-modal-ignore-dirty")) return false // a tab choice is not something typed
      if (field.type === "checkbox" || field.type === "radio") return field.checked !== field.defaultChecked
      return field.value !== field.defaultValue
    })
  }

  // One question per attempt to close: a click on the backdrop reaches both the browser's own dismiss and the handler above.
  confirmDiscard() {
    if (!this.dirty()) return true
    if (this.asked && Date.now() - this.asked.at < 500) return this.asked.answer

    const answer = window.confirm(this.discardMessageValue)
    this.asked = { at: Date.now(), answer }
    return answer
  }

  // The "Cancel" link inside the form: close instead of navigating (as a page it is just a link).
  close(event) {
    event.preventDefault()
    this.element.close()
  }

  // The guide pop-up's two forms: a choice was made, so closing the dialog on the way out does not count as "do it myself".
  chose() {
    this.chosen = true
  }

  // "Yes, guide me": the form posts into a new tab (target=_blank), so this page stays; once the post is on its way the pop-up closes here.
  choseElsewhere() {
    this.chosen = true
    setTimeout(() => this.element.close())
  }

  // An offer that is only a nudge (the free sticker) is put away for the rest of this browser session once it is closed (data-modal-remember-value).
  putAway() {
    if (!this.rememberValue) return false
    try { return window.sessionStorage.getItem(`modal-put-away:${this.rememberValue}`) === "1" } catch { return false }
  }

  closed() {
    const refresh = this.stale && !this.leaving
    if (!refresh) this.returnFocus() // after a refresh the new page's gear gets it (refreshBehind)
    this.forgetAddress()
    if (this.rememberValue && !this.leaving) { try { window.sessionStorage.setItem(`modal-put-away:${this.rememberValue}`, "1") } catch { /* private mode: it just comes back */ } }
    this.noteTargets.forEach((note) => note.remove()) // said once: the next open starts without it
    this.empty()
    if (refresh) this.refreshBehind()
    // The guide pop-up closed without a choice (Escape, a click outside): that is "No, I'll do it myself".
    if (this.hasDismissTarget && !this.chosen) {
      this.chosen = true
      this.dismissTarget.requestSubmit()
    }
  }

  // The page's address asks for this pop-up (data-modal-open-param-value, e.g. /dashboard?orders=1).
  askedForByAddress() {
    return Boolean(this.openParamValue && this.srcValue) && new URLSearchParams(window.location.search).get(this.openParamValue) === "1"
  }

  // Closed by the person (not by leaving the page): the parameter goes out of the address, keeping Turbo's own history state.
  forgetAddress() {
    if (this.leaving || !this.askedForByAddress()) return
    const url = new URL(window.location.href)
    url.searchParams.delete(this.openParamValue)
    window.history.replaceState(window.history.state, "", url)
  }

  // The page behind is out of date (the coins a cancel gave back): load it again where it is, as Turbo's page refresh (a "replace" visit of this same address:
  // no cached copy is shown first, the scroll stays, nothing is added to the history), then give focus back to the gear on the new page.
  //
  // What happens after it belongs to this one visit only: if another visit starts first (the player follows a link while it loads), nothing is focused, ever.
  // If the player opened the pop-up again while it loaded, the new page opens it again (its own gear link, so the list is fresh) instead of losing it.
  refreshBehind() {
    this.stale = false
    if (this.refreshing) return
    this.refreshing = true
    if (!window.Turbo?.visit) return window.location.reload()

    const url = document.baseURI
    const dialog = this.element
    const id = dialog.id
    const frameId = this.frameValue
    const selector = this.returnFocusValue
    let timer = null
    const stop = () => {
      document.removeEventListener("turbo:visit", onVisit)
      document.removeEventListener("turbo:load", onLoad)
      clearTimeout(timer)
      this.refreshing = false
    }
    const onVisit = (event) => { if (event.detail.url !== url) stop() } // someone else's visit: this one is over
    const onLoad = (event) => {
      stop()
      if (event.detail.url !== url) return
      if (dialog.open) return document.querySelector(`a[data-turbo-frame="${frameId}"]`)?.click() // reopened while it loaded: open it on the new page
      if (!id || !selector || document.querySelector("dialog[open]")) return
      for (let node = document.getElementById(id)?.previousElementSibling; node; node = node.previousElementSibling) {
        const target = node.querySelector(selector)
        if (target) return target.focus({ preventScroll: true }) // the refresh kept the scroll: the gear is at the top of the page
      }
    }
    document.addEventListener("turbo:visit", onVisit)
    document.addEventListener("turbo:load", onLoad)
    timer = setTimeout(stop, 15000) // a visit that never finishes leaves nothing armed
    window.Turbo.visit(url, { action: "replace", shouldCacheSnapshot: false, refresh: { scroll: "preserve" } })
  }

  // The native dialog puts focus back on the element that had it before it opened. When that was a menu item in a menu that has closed since, it cannot take
  // focus, so the element named by data-modal-return-focus-value (looked up in the dialog's earlier siblings, so the gear's <details>) gets it instead.
  returnFocus() {
    if (!this.returnFocusValue || this.leaving) return
    // The nearest earlier sibling that holds it: the Settings pop-up sits right after the gear's <details>, the orders pop-up after the Settings one.
    for (let node = this.element.previousElementSibling; node; node = node.previousElementSibling) {
      const target = node.querySelector(this.returnFocusValue)
      if (target) return target.focus()
    }
  }

  // The frame's page has loaded: the #section the link that opened it pointed at (/settings#profile) is scrolled into view, inside the dialog.
  loaded(event) {
    if (!this.frame || event.target !== this.frame) return
    if (this.hasChangedTarget) this.stale = true // the same as changedTargetConnected, in case the frame's load is reported first
    // A preload that arrived while the pop-up is closed: kept, hidden, for the next open (an answer that changed something is not a preload: below).
    // One that arrived after the pop-up was opened over it carries on as a normal load.
    if (this.preloading) {
      this.preloading = null
      if (!this.element.open && !this.stale) return void (this.preloadedAt = Date.now())
    }
    // An answer that arrived after the pop-up was closed (a cancel still on its way): the frame goes back to empty, and if it changed something the page
    // behind is refreshed now (closing it already happened).
    if (!this.element.open) {
      this.empty()
      if (this.stale && !this.leaving) this.refreshBehind()
      return
    }
    if (this.frameLoaded) this.noteTargets.forEach((note) => note.remove()) // a second load is a result of its own (a cancel): the redirect's message is old news
    this.frameLoaded = true
    const id = this.section
    this.section = null
    if (id) this.frame.querySelector(`#${CSS.escape(id)}`)?.scrollIntoView({ block: "start" })
  }

  // turbo:before-cache: never let Turbo snapshot an open modal.
  reset() {
    this.chosen = true
    this.leaving = true
    if (this.element.open) this.element.close()
    this.empty()
  }

  // A saved project redirects to the dashboard (or the projects page), which has no such frame: Turbo reports the frame as missing.
  // That is the success signal, so go there for real. A fresh visit (not the frame's copy of the page), so it has the normal layout.
  visit(event) {
    if (!this.frame || !this.frame.contains(event.target)) return
    event.preventDefault()
    // A preload that came back without the frame (signed out meanwhile: a redirect to sign in) never moves the page: it is dropped, and a click loads
    // the frame (and follows that redirect) as before.
    if (this.preloading && !this.element.open) return this.preloadGaveUp()
    event.detail.visit(event.detail.response.url)
  }

  empty() {
    this.frameLoaded = false
    this.preloading = null
    this.preloadedAt = null
    if (!this.frame) return
    this.frame.removeAttribute("src")
    this.frame.innerHTML = this.placeholder
  }
}
