// Loads Basecoat's script (the pinned "basecoat" module, vendor/javascript/basecoat.js, unmodified) on every page, and makes it
// safe on a site that already has its own .tabs, .toast, .sheet, .select ... markup.
//
// 1. Gated by kind. basecoat.js registers one component per kind with a selector (".tabs:not([data-tabs-initialized])") and
//    attaches to every match. A kind that is not switched on (not imported in app/assets/tailwind/application.css, so
//    <meta name="basecoat-kinds"> does not list it) would attach to the site's own elements of the same name and change their
//    behavior. So each registration of an off kind gets a selector that matches nothing. The vendored file is not touched: the
//    accessor on window.basecoat below sees the object basecoat.js creates and wraps its `register`.
// 2. Turbo. basecoat.js starts a MutationObserver on the <body> it sees at DOMContentLoaded. A Turbo visit replaces <body>, so the
//    observer would watch a detached node and a part on the new page would never start. On every turbo:load after the first the
//    observer is moved to the new body and every part is initialized again; `force` first destroys what a restored cache copy
//    still claims to have initialized, so nothing is bound twice.
const KIND_OF = { select: "fields", range: "fields", toaster: "toast" } // registrations whose name is not their kind

const enabled = new Set((document.querySelector('meta[name="basecoat-kinds"]')?.content || "").split(/\s+/).filter(Boolean))
const NOTHING = ":not(*)"

let api
Object.defineProperty(window, "basecoat", {
  configurable: true,
  get() { return api },
  set(value) {
    api = value
    const register = value.register
    value.register = (name, definition, init) => {
      const options = typeof definition === "object" ? definition : { selector: definition, init }
      const kind = KIND_OF[name] || name
      return register(name, enabled.has(kind) ? options : { ...options, selector: NOTHING })
    }
  }
})

// The body basecoat.js's observer is on. A Turbo visit swaps <body>; when it has changed, move the observer to the new one and start
// the parts again. Listening before the import resolves means no visit can slip past, and comparing bodies (not a "first load" flag)
// means a visit that lands before the script is ready is still handled.
let observedBody = null
const restart = () => {
  if (!window.basecoat || document.body === observedBody) return
  window.basecoat.stop()
  window.basecoat.start()
  window.basecoat.initAll({ force: observedBody !== null }) // force destroys what a restored cache copy still claims to have initialized
  observedBody = document.body
}
document.addEventListener("turbo:load", restart)

await import("basecoat")

// basecoat.js initializes on DOMContentLoaded; this module can finish after it, so do the same here (both are idempotent).
restart()
