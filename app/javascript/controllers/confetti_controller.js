import { Controller } from "@hotwired/stimulus"

// A short burst of confetti on a <canvas> that covers the window (nps.css: .nps-confetti, fixed, no pointer events, hidden from assistive
// tech). Orpheus asks for it after an answer (nps-orpheus:thanked). Cosmetic only: skipped for prefers-reduced-motion, and the colours are
// read from the page's own design tokens, so there is no colour written down here.
const PIECES = 70
const LIFE = 1800 // ms
const TOKENS = ["--color-pink", "--color-yellow", "--color-blue", "--color-logo-sky", "--color-cream-edge"]

export default class extends Controller {
  disconnect() {
    cancelAnimationFrame(this.frame)
  }

  burst() {
    if (matchMedia("(prefers-reduced-motion: reduce)").matches || this.frame) return

    const canvas = this.element
    const ratio = Math.min(window.devicePixelRatio || 1, 2)
    canvas.width = Math.round(window.innerWidth * ratio)
    canvas.height = Math.round(window.innerHeight * ratio)
    const context = canvas.getContext("2d")
    if (!context) return

    const style = getComputedStyle(document.documentElement)
    const colors = TOKENS.map((name) => style.getPropertyValue(name).trim()).filter(Boolean)
    // They fly out of the bottom-right corner, where Orpheus stands.
    const originX = canvas.width - 130 * ratio
    const originY = canvas.height - 90 * ratio
    const pieces = Array.from({ length: PIECES }, (_, index) => {
      const angle = Math.PI * (1 + Math.random() * 0.55) + Math.PI * 0.1
      const speed = (5 + Math.random() * 9) * ratio
      return { x: originX, y: originY, vx: Math.cos(angle) * speed, vy: Math.sin(angle) * speed, w: (6 + Math.random() * 6) * ratio, h: (4 + Math.random() * 5) * ratio,
               turn: Math.random() * Math.PI, spin: (Math.random() - 0.5) * 0.4, color: colors[index % colors.length] || "currentColor" }
    })

    const start = performance.now()
    const step = (now) => {
      const age = now - start
      context.clearRect(0, 0, canvas.width, canvas.height)
      if (age >= LIFE) {
        this.frame = null
        return
      }
      const fade = age > LIFE * 0.6 ? 1 - (age - LIFE * 0.6) / (LIFE * 0.4) : 1
      context.globalAlpha = Math.max(0, fade)
      pieces.forEach((piece) => {
        piece.vy += 0.28 * ratio
        piece.vx *= 0.99
        piece.x += piece.vx
        piece.y += piece.vy
        piece.turn += piece.spin
        context.save()
        context.translate(piece.x, piece.y)
        context.rotate(piece.turn)
        context.fillStyle = piece.color
        context.fillRect(-piece.w / 2, -piece.h / 2, piece.w, piece.h)
        context.restore()
      })
      this.frame = requestAnimationFrame(step)
    }
    this.frame = requestAnimationFrame(step)
  }
}
