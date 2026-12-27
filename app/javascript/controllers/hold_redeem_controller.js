import { Controller } from "@hotwired/stimulus"

// Hold to redeem, in the item pop-up (shop/_redeem). Pressing charges the button: a fill grows left to right, the button, the prize and the sheet
// shake harder as it charges, and a recorded charge-up sound (app/assets/audio/redeem-charge.mp3) speeds up and swells with it. Let go early and the charge drains back and the sound fades out; nothing is ordered.
// At full charge it goes off (the explosion gif and the recorded explosion sound, app/assets/audio/redeem-explosion.mp3) and then the order form posts, the same form the order page sends.
// Space and Enter can be held. Both sounds are files, fetched and decoded ahead of the press; if the explosion file has not loaded, nothing plays.
//
// Sound credit: redeem-charge.mp3 is "Doomsday Laser Cannon" (doomsday_laser_cannon_short.wav, first 2 s, mono, normalized), CC0,
// on OpenGameArt: https://opengameart.org/content/doomsday-laser-cannon-sound-effect
//
// Three states for the button (`mode`):
//   hold  ready to be held;
//   wait  a posted item whose address has not loaded or been chosen yet (the button is disabled);
//   link  a posted item with no address to send to (or Hack Club Auth can't answer): the button is a plain press that opens the order page.
// With reduced motion nothing shakes and the burst is a quick flash; it still has to be held, so a stray tap never orders.
//
// Test hooks (Stimulus values, so a test sets them on the controller's element): `duration` (ms to full charge), `boomDelay` (ms between the burst
// and the post), `timeScale` (multiplies the burst's animation times, to slow it for a screenshot).
const COLORS = ["#ff4797", "#ffd000", "#1472d5", "#fffef5", "#d2276e", "#03bdfc"]
const reduced = () => matchMedia("(prefers-reduced-motion: reduce)").matches
const rand = (min, max) => min + Math.random() * (max - min)

export default class extends Controller {
  static targets = ["button", "form", "hint", "status"]
  static values = {
    duration: { type: Number, default: 1700 },
    boomDelay: { type: Number, default: 650 },
    timeScale: { type: Number, default: 1 },
    shipped: Boolean,
    instant: Boolean, // one click goes off at once (the free sticker's pop-up): no charge, no hold hint, the same boom, sound and post
    verb: { type: String, default: "redeem" }, // "redeem", or "claim" on the free sticker's pop-up: only the words read out to a screen reader change
    fallbackUrl: String,
    explosionImage: String, // the explosion picture (a gif that plays once), shown at the boom
    chargeUrl: String, // the charge-up sound file
    explosionUrl: String // the explosion sound file (asset pipeline path), fetched and decoded on the first press so it plays the instant it goes off
  }

  connect() {
    this.p = 0
    this.holding = false
    this.fired = false
    this.mode = "wait"
    this.dialog = this.element.closest("dialog")
    this.frame = this.element.querySelector("turbo-frame")
    this.observer = new MutationObserver(() => this.sync())
    if (this.frame) this.observer.observe(this.frame, { childList: true, subtree: true })
    this.onClose = () => this.reset()
    this.onPageshow = (event) => { if (event.persisted) this.reset() }
    this.dialog?.addEventListener("close", this.onClose)
    window.addEventListener("pageshow", this.onPageshow)
    this.sync()
    if (this.instantValue) this.preload() // nothing to hold, so the sounds are fetched now, ready for the click
  }

  disconnect() {
    this.observer?.disconnect()
    this.dialog?.removeEventListener("close", this.onClose)
    window.removeEventListener("pageshow", this.onPageshow)
    cancelAnimationFrame(this.raf)
    clearTimeout(this.postTimer)
    this.silence()
    this.cleanup()
    this.ctx?.close?.().catch(() => {})
  }

  // ---- state -------------------------------------------------------------------------------------------------------------------------------

  get select() { return this.element.querySelector("select[name=address_id]") }

  sync() {
    if (this.fired) return
    if (!this.shippedValue) this.mode = "hold"
    else if (this.select) this.mode = this.select.value ? "hold" : "wait"
    else if (!this.frame || !this.frame.querySelector("[data-address-card-loading]")) this.mode = "link"
    else this.mode = "wait"
    this.buttonTarget.disabled = this.mode === "wait"
    this.hintTarget.textContent = { hold: this.instantValue ? "" : "Hold", wait: "Choose an address", link: "" }[this.mode]
    if (this.mode !== "hold" && this.holding) this.release()
  }

  reset() {
    if (this.fired) return // the order is already on its way
    this.holding = false
    this.p = 0
    cancelAnimationFrame(this.raf)
    this.raf = null
    this.silence()
    this.settle()
    this.say("")
  }

  // ---- input -------------------------------------------------------------------------------------------------------------------------------

  press(event) {
    if (this.instantValue || event.button !== 0 || this.mode !== "hold") return
    try { event.currentTarget.setPointerCapture(event.pointerId) } catch {}
    this.begin()
  }

  release() {
    if (!this.holding) return
    this.holding = false
    navigator.vibrate?.(0)
    this.silence() // let go early: the charge sound fades out at once while the bar drains
    this.say(`Not ${this.verbValue === "claim" ? "claimed" : "redeemed"}`)
  }

  keyPress(event) {
    if (this.instantValue) return // Enter and Space press the button, and its click goes off (once: `fired` stops a second)
    if (event.key !== " " && event.key !== "Enter") return
    if (this.mode !== "hold") return // in link mode the button's own click goes to the order page
    event.preventDefault()
    if (!event.repeat) this.begin()
  }

  keyRelease(event) {
    if (event.key === " " || event.key === "Enter") this.release()
  }

  // A click is never a hold. The link state opens the page; an instant button (one click) goes off.
  click(event) {
    event.preventDefault()
    if (this.mode === "link") this.visit()
    else if (this.instantValue && this.mode === "hold" && !this.fired) {
      this.audio?.resume?.() // this click is the gesture that lets the sound play
      this.fire()
    }
  }

  noMenu(event) { event.preventDefault() } // a long press on a phone would open the browser's menu

  visit() {
    const url = this.fallbackUrlValue
    if (window.Turbo) window.Turbo.visit(url)
    else window.location.assign(url)
  }

  // ---- charging ----------------------------------------------------------------------------------------------------------------------------

  begin() {
    if (this.mode !== "hold" || this.holding || this.fired) return
    this.holding = true
    this.say(`Hold to ${this.verbValue}`)
    this.preload()
    this.soundStart()
    if (!this.raf) {
      this.last = performance.now()
      this.raf = requestAnimationFrame((now) => this.step(now))
    }
  }

  step(now) {
    const dt = Math.max(0, now - this.last) // a frame time can be a hair before the press time
    this.last = now
    const duration = Math.max(1, this.durationValue)
    this.p = Math.max(0, this.holding ? Math.min(1, this.p + dt / duration) : this.p - dt / (duration * 0.25))
    this.paint()
    if (this.holding && this.p >= 1) return this.fire()
    if (!this.holding && this.p <= 0) {
      this.raf = null
      this.silence()
      this.settle()
      return
    }
    this.raf = requestAnimationFrame((time) => this.step(time))
  }

  paint() {
    const p = this.p
    this.buttonTarget.style.setProperty("--hold", p.toFixed(3))
    if (!reduced()) {
      const amp = p * (0.6 + 5 * p) // gentle at first, hard near the end
      this.shake(this.buttonTarget, amp, 0.12)
      this.shake(this.art, amp * 0.7, 0.1)
      this.shake(this.sheet, amp * 0.3, 0)
      if (this.art) this.art.style.scale = (1 + 0.06 * p * p).toFixed(3)
      if (this.holding && p > 0.05 && performance.now() - (this.buzzed || 0) > 110) {
        this.buzzed = performance.now()
        navigator.vibrate?.(8 + Math.round(40 * p))
      }
    }
    this.soundUpdate()
  }

  shake(element, amp, tilt) {
    if (!element) return
    element.style.translate = amp < 0.05 ? "" : `${rand(-amp, amp).toFixed(2)}px ${rand(-amp, amp).toFixed(2)}px`
    if (tilt) element.style.rotate = amp < 0.05 ? "" : `${rand(-amp, amp).toFixed(2) * tilt}deg`
  }

  settle() {
    this.buttonTarget.style.setProperty("--hold", "0")
    for (const element of [this.buttonTarget, this.art, this.sheet]) {
      if (element) { element.style.translate = ""; element.style.rotate = ""; element.style.scale = "" }
    }
  }

  get art() { return this.dialog?.querySelector(".item-sheet__image, .item-sheet__emoji, .sticker-art, .event-sticker") }
  get sheet() { return this.dialog?.querySelector(".item-sheet") }

  // ---- going off ---------------------------------------------------------------------------------------------------------------------------

  fire() {
    this.fired = true
    this.holding = false
    this.raf = null
    this.p = 1
    this.buttonTarget.style.setProperty("--hold", "1")
    this.settle()
    this.buttonTarget.style.setProperty("--hold", "1")
    this.buttonTarget.classList.add("is-fired")
    this.buttonTarget.setAttribute("aria-busy", "true")
    this.hintTarget.textContent = ""
    this.say(this.verbValue === "claim" ? "Claiming" : "Redeeming")
    this.silence(true)
    if (reduced()) {
      this.playExplosion(0.5)
    } else {
      this.playExplosion(1)
      this.burst()
      navigator.vibrate?.([70, 30, 130])
    }
    this.postTimer = setTimeout(() => this.post(), reduced() ? 220 : this.boomDelayValue)
  }

  post() {
    this.formTarget.requestSubmit()
  }

  // The post failed outright (offline): let them hold again. A redirect (success, or the order page's own refusal) leaves this page anyway.
  submitted(event) {
    if (event.detail?.success) return
    this.fired = false
    this.buttonTarget.classList.remove("is-fired")
    this.buttonTarget.removeAttribute("aria-busy")
    this.p = 0
    this.sync()
    this.say("")
  }

  // The explosion is Armand's pixel-art gif (app/assets/images/redeem-explosion.gif, 25 frames, plays once), shown big in a layer of its own: a fixed box over the whole
  // screen, appended inside the dialog so it sits in the dialog's top layer (above the backdrop), with nothing to clip it. It is centered on the button and starts from
  // its first frame every time (a fresh src with a changing query). At the same moment the sheet shakes.
  burst() {
    if (!this.dialog) return
    this.cleanup()
    const scale = this.timeScaleValue
    const from = this.buttonTarget.getBoundingClientRect()
    const root = document.createElement("div")
    root.className = "redeem-burst"
    root.setAttribute("aria-hidden", "true")
    this.dialog.append(root)
    const origin = root.getBoundingClientRect() // a transformed dialog would make "fixed" relative to it; take the difference back out
    const img = document.createElement("img")
    img.className = "redeem-burst__gif"
    img.alt = ""
    img.style.left = `${from.left + from.width / 2 - origin.left}px` // centered on the button across
    img.src = `${this.explosionImageValue}${this.explosionImageValue.includes("?") ? "&" : "?"}play=${Date.now()}`
    root.append(img)
    // and centered on it down too, unless that would push the picture off the screen: then slid up or down until all of it is on the screen (it may cover the art)
    const half = img.getBoundingClientRect().height / 2
    const wanted = from.top + from.height / 2
    const center = Math.min(Math.max(wanted, half), Math.max(half, window.innerHeight - half))
    img.style.top = `${center - origin.top}px`
    this.burstEl = root
    this.shakeSheet(scale)
    this.art?.animate([{ scale: 1 }, { scale: 1.3, offset: 0.2 }, { scale: 1 }], { duration: 560 * scale, easing: "ease-out" })
    this.cleanupTimer = setTimeout(() => this.cleanup(), 2100 * scale)
  }

  // The whole pop-up jolts at the boom: a few hard jumps that die away.
  shakeSheet(scale) {
    const sheet = this.sheet
    if (!sheet) return
    const jolt = [[0, 0], [-14, 9], [16, -11], [-12, -7], [10, 8], [-7, 4], [5, -3], [-2, 2], [0, 0]]
    sheet.animate(jolt.map(([x, y], i) => ({ translate: `${x}px ${y}px`, rotate: `${(x / 14).toFixed(2)}deg`, offset: i / (jolt.length - 1) })), { duration: 460 * scale, easing: "linear" })
    sheet.animate([{ scale: 1 }, { scale: 1.05, offset: 0.12 }, { scale: 1 }], { duration: 420 * scale, easing: "ease-out" })
  }

  cleanup() {
    clearTimeout(this.cleanupTimer)
    this.burstEl?.remove()
    this.burstEl = null
  }

  say(text) { if (this.hasStatusTarget) this.statusTarget.textContent = text }

  // ---- sound (two recorded files, decoded once through WebAudio so they start the instant they are needed) ---------------------------------------

  get audio() {
    if (this.ctx) return this.ctx
    const Context = window.AudioContext || window.webkitAudioContext
    if (!Context) return null
    try { this.ctx = new Context() } catch { return null }
    return this.ctx
  }

  // Fetched and decoded when the pointer comes near the button (or on the press): a hold takes long enough for the rest.
  preload() {
    this.load("charge", this.chargeUrlValue)
    this.load("explosion", this.explosionUrlValue)
  }

  async load(name, url) {
    this.buffers ||= {}
    this.loading ||= {}
    if (this.buffers[name] || this.loading[name] || !url || !this.audio) return
    this.loading[name] = true
    try {
      const response = await fetch(url)
      this.buffers[name] = await this.audio.decodeAudioData(await response.arrayBuffer())
    } catch {
      this.loading[name] = false // the next press tries again
    }
  }

  // The charge-up riser loops while held; its speed (so its pitch) and its volume follow the charge.
  soundStart() {
    if (this.snd) return
    const ctx = this.audio
    const buffer = this.buffers?.charge
    if (!ctx || !buffer) return
    ctx.resume?.()
    const source = ctx.createBufferSource()
    source.buffer = buffer
    source.loop = true
    source.playbackRate.value = 0.7
    const level = ctx.createGain()
    level.gain.value = 0.1
    source.connect(level).connect(ctx.destination)
    source.start()
    this.snd = { source, level }
  }

  soundUpdate() {
    const snd = this.snd
    if (!snd) return
    const t = this.ctx.currentTime
    snd.source.playbackRate.setTargetAtTime(0.7 + 1.1 * this.p * this.p, t, 0.04)
    snd.level.gain.setTargetAtTime(0.1 + 0.7 * this.p, t, 0.04)
  }

  silence(quick = false) {
    const snd = this.snd
    if (!snd) return
    this.snd = null
    const t = this.ctx.currentTime
    snd.level.gain.cancelScheduledValues(t)
    snd.level.gain.setTargetAtTime(0, t, quick ? 0.01 : 0.04)
    try { snd.source.stop(t + 0.3) } catch {}
  }

  playExplosion(volume) {
    const ctx = this.audio
    const buffer = this.buffers?.explosion
    if (!ctx || !buffer) return // not loaded: nothing plays
    const source = ctx.createBufferSource()
    source.buffer = buffer
    const level = ctx.createGain()
    level.gain.value = volume
    source.connect(level).connect(ctx.destination)
    source.start()
    this.element.dataset.explosionStarted = String(Math.round(performance.now())) // lets a test see the file begin
  }
}
