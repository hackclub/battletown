# Porting the site to Basecoat

Rule from the owner: the user experience is unchanged, only more consistent. Basecoat (1.3.0, vendored unmodified in
`vendor/basecoat/` and `vendor/javascript/basecoat.js`) is loaded on every page; each kind of part is switched on one at a time.

## What is on every page

- `app/assets/tailwind/application.css` builds to `vendor/assets/builds/tailwind.css`. The application layout links it FIRST,
  before `stylesheet_link_tag :app`, so its cascade layers (`tw-theme, bc-reset, basecoat, battletown, tw-utilities`) rank below
  the site's (`reset, base, layout, components, utilities`) and all unlayered page CSS.
- `<body class="basecoat">` carries the theme variables (`theme/core.css`). A part dropped anywhere is themed with no wrapper.
- `app/javascript/basecoat_loader.js` (imported by `application.js`) loads `basecoat.js`, attaches only the kinds that are on, and
  restarts it after a Turbo visit.
- `/dev/basecoat` is a standalone page with its own build (`showcase.css`: every kind, the broad reset, no site CSS).

## How unported kinds stay inert

Basecoat and `components.css` share class names. A Basecoat rule that loses a conflict still leaks every property the site does not
set, so a kind whose class names the site uses is simply not imported. A kind is a bundle, `kinds/<kind>.css`: Basecoat's structure
file + its Vega slice (`vega/<kind>.css`, generated from `vendor/basecoat/styles/vega.css` by `bin/rails basecoat:split`) + its theme
partial (`theme/<kind>.css`). `application.css` has one import line per kind: uncommented = on, commented with the class that
holds it back = off. The meta tag `basecoat-kinds` (from the same file, `BasecoatHelper.kinds_on`) tells the script which kinds to
attach to. The reset is scoped to each kind's roots inside its partial; the broad reset exists only in `showcase.css`.

Utilities: `source(none)` plus an explicit `@source` list. Add a view/partial/controller path to `application.css` when you port it.
Never `@source` a whole directory of unported templates (every word like `table`, `block`, `hidden`, `container` would become a
utility). The test "no utility class ... is a class the site's stylesheets define" fails when one would restyle an old page.

## Switch a kind on (the recipe)

1. In `components.css` (and any page stylesheet that restyles the kind) delete the legacy rules for the kind. Put what the site
   needs on top into `theme/<kind>.css` so the pixels do not move (`.basecoat .x` selectors, in `@layer battletown`).
2. In `application.css` uncomment `@import "./kinds/<kind>.css";` (remove the "held back by" comment).
3. Change the markup: legacy modifier to Basecoat attribute (below), and add the view to `@source` if it uses utilities.
4. `bin/rails tailwindcss:build`; run the screenshot harness (0 differing shots) and the computed-style diff.
5. `bin/rails test`; the "kind that is on" test lists any class the site still uses for it.

## Modifier map

Verified against `components.css` (2026-12-15). A legacy modifier becomes a Basecoat `data-variant` / `data-size` ONLY when the theme
partial for the kind defines that variant with the same look. Add the named variant to `theme/<kind>.css` first (rulings: a page
never overrides the part; a look the part lacks becomes a named variant).

| Legacy | Basecoat | Note |
| --- | --- | --- |
| bare `.btn` (cream face, navy label) | `btn` + `data-variant="cream"` | DONE (button port). The theme's default `.btn` is pink, so the cream button names itself. |
| `btn--primary` | `btn` + `data-variant="primary"` | DONE. Pink; no attribute at all also gives pink. Site markup writes it explicitly so page CSS can target it. Label stays cream (`--color-primary-contrast`), not the theme's white: open pick. |
| `btn--lg`, `btn--cta`, `btn--primary btn--lg` | `data-size="lg"` | DONE. A primary large button takes `--color-cta` (the same pink). `btn--cta` was only in the styleguide: now primary + lg. |
| `btn--sm` | `data-size="sm"` | DONE. Height stays 44px. |
| `btn--block` | `data-width="block"` | DONE (a site attribute: `display:flex; width:100%`). |
| Sign in in the onboarding top strip (a plain bold text submit) | `btn` + `data-variant="strip"` | DONE (bcp2/entry). No fill, no edge, 44px tap height, hover link color + underline, navy focus ring, no press nudge, no fade (`transition: all 0s`), the browser's own tap flash. `<%= button_to "Sign in", path, class: "btn", data: { variant: "strip" } %>` |
| `btn` wrapping label | `data-wrap="text"` | DONE (a site attribute: the label wraps and centers, `max-inline-size: 100%`; the YSWS "Nevermind" button). |
| `btn--danger` | `data-variant="destructive"` | DONE. Label cream, as before. |
| `btn--ghost` | `data-variant="ghost"` | DONE. Hover: cream fill + underline, as before (not the Basecoat blue tint). |
| `btn--icon` | none | dead modifier, dropped. |
| (the toast's dismiss cross) | `data-variant="bare"` | NEW (bcp2/menus): no fill, no edge, takes the ink it sits on. Used only inside a toast. |
| `.slab-btn` | custom, never `.btn` | unchanged. |
| `progress.onboarding-top__bar` (the hairline across the top) | `progress` + `data-variant="strip"` | DONE (bcp2/entry). 4px, square, logo blue on the pale tint, fill slides 500ms. |
| `badge` (bare) / `badge--primary/success/warning/danger/info/muted/active` | `badge` + `data-variant="plain"` (bare cream pill) / `primary` (active too) / `success` / `warning` / `destructive` / `info` / `muted` | ported in bcp/surfaces: `theme/badge.css`. No attribute = the theme default (pink), so every bare badge says `plain`. Helpers (`admin_badge`, `*_BADGES` constants) now carry the variant name, not a class. |
| `alert--success/warning/danger`, `alert__title` | `data-variant="success|warning|destructive"` (no attribute = info), `data-title` on the title element | ported: `theme/alert.css`. `alert--error` had no CSS (dropped). `.error-summary` is an alert with `data-variant="destructive"` plus its own rules in the theme. `.flash` and toasts are the overlays package. |
| `card--chunky/cream/flat/sky`, `card--cream card--flat`, `card--tight`, `card__title`, `card__media` | `data-variant="chunky|cream|flat|sky|cream-flat"`, `data-size="sm"`, `card-title`, `card-media` | ported: `theme/card.css`. Staff edges are the named grounds `admin` / `dev` / `review` (applied by `.admin-page` etc. or by attribute). |
| `progress`, `progress__head/label/text/bar`, `progress--goal/boss/prize/ship/sm` | game bars: `meter`, `meter__head/label/text/bar`, `meter--goal/boss/prize/ship/sm` (custom, components.css, not Basecoat). Plain bars: `<progress class="progress" max value>` (`data-variant="admin"` for the metrics bar) | ported: `theme/progress.css`. The goal, boss, ship, free-sticker and landing bars are custom and only renamed. |
| `empty__title/text/actions` | `<div class="empty"><header><h2>..</h2><p>..</p></header><footer>..</footer></div>` | ported: `theme/empty.css`. A bare `<p class="empty">` stays (two in admin/nps); a one-line message on a staff page is `<p class="empty" data-variant="line">` (see Admin variants): on the header/footer contract its text would turn from navy to the muted color, a visible change (open pick). |
| `table-wrap`, `table--zebra` | `table-container`, `data-variant="zebra"` | ported: `theme/table.css`. `.num` stays a cell helper. |
| `.modal` + `modal--settings/orders` | `dialog` + `data-variant="sheet"` | the legacy classes stay on the element as hooks (JS, tests, the screenshot manifest), with no CSS behind them |
| `modal--simtime` | `data-variant="sheet staff"` | orange bottom edge |
| `modal--goal` (+ `--crew`, `--boosts`, `--quests`, `--ship`) | `data-variant="goal"` (+ `crew`, `boosts`, `quests`, `ship`) | variants combine as space-separated tokens |
| `modal--guide` | `data-variant="guide"` | |
| `modal--item`, `modal--sticker` | `data-variant="item"` | see-through |
| `nps-sheet` | `data-variant="orpheus"` | |
| bare `.modal` (project modal) | `dialog` (no variant) | |
| `admin-table--cards` (phone: one card per row) | `table` + `data-variant="zebra cards"` (tokens combine; the old class `admin-table--cards` is gone) | bcp2/admin: `theme/table.css`, with the admin cell helpers (`.admin-table*`). |
| `.admin-pager__off` (disabled pager end) | `btn` `data-variant="off"` + `aria-disabled="true"` | bcp2/admin: `theme/button.css`. |
| boss tabs, analytics report links, NPS view row | one `nav.admin-filters` row (no `admin-filter` hook classes any more) of `btn` pills, `data-variant="cream"`, current `primary` + `aria-current` | bcp2/admin: links to other URLs are navigation, not scripted tabs. |
| `.review-tabs` | `.tabs` + tablist `data-variant="pill"` | |
| bare `<input>`, `<textarea>`, `<select>` (the old element defaults) | `class="input"`, `class="textarea"`, `class="select"` (a `<select>` is `select.select`) | the site look (white, 2px field border, 44px, cream inner edge) is the default of `theme/fields.css`. Two named variants exist: `data-variant="recessed"` (the landing email field) and `data-variant="inline"` (a field that reads as plain text until hovered or focused). A file, color or range input has no part and stays bare. |
| bare `<input type=checkbox/radio>` | `class="input"` (also on a `role="switch"` input) | the browser's own 24px control with the pink accent. A switch is drawn by the fields theme (below, `input.input[role="switch"]`). |
| bare `<label>` (bold by default) | `class="label"` (also `label visually-hidden`, `label option`) | bold. Every `<label>` carries it; the Basecoat label look is reset on site pages. |
| `.field`, `.field__hint`, `.field__error`, `.field--invalid` | `.field` is the Basecoat field; the three others stay site classes (components.css) | the hint and error are paragraphs and must beat the base layer's paragraph margin. |
| `.option`, `.toggle-group`, `.toggle` | unchanged, in components.css | hand-built, Basecoat has no option row or pill toggle (open pick). |

## How to use button

`.btn` is on (kinds/button.css, theme/button.css). All look lives in the theme partial, in the cascade layer `battletown-button`
(declared in application.css between the site's `layout` and `components` layers: above `base`, so it beats the site's `a` link rules
on `<a class="btn">`; below `components` and every page stylesheet, so a page still recolors with `--btn-bg`, `--btn-fg`, `--btn-border`,
`--btn-min-h`, `--btn-pt/px/pb`). Never write a new `.btn` look in a page stylesheet if a variant exists; add a named variant to the partial.
Attributes: `data-variant` primary | cream | ghost | destructive (site) and secondary | blue | outline | link (Basecoat extras);
`data-size` sm | lg; `data-width="block"`. In page CSS select them as `.x :where(.btn)[data-variant="ghost"]` (keeps the old specificity).

```erb
<%# pink, the main action %>        <button type="submit" class="btn" data-variant="primary">Save</button>
<%# big pink call to action %>      <button class="btn" data-variant="primary" data-size="lg">Ship it</button>
<%# cream, the plain button %>      <%= link_to "Back", path, class: "btn", "data-variant": "cream" %>
<%# small %>                        <button class="btn" data-variant="cream" data-size="sm">Change</button>
<%# quiet %>                        <button class="btn" data-variant="ghost">Cancel</button>
<%# danger %>                       <%= button_to "Delete", path, method: :delete, class: "btn", "data-variant": "destructive" %>
<%# full width %>                   <button class="btn" data-variant="primary" data-width="block">Set as goal</button>
```
In JS: `button.className = "btn"; button.dataset.variant = "cream"` (toggle a state by changing `dataset.variant`, as option_picker does).
The Basecoat script has nothing to attach for buttons. The onboarding pages no longer link a frozen whole-library CSS (it is deleted); the sign-up
funnel is a named ground, `.onboarding-page`, written in `theme/button.css` (see "Onboarding ground" below).

## How to use dialog

The `<dialog class="dialog">` IS the panel (Basecoat's own markup makes its first child the panel; theme/dialog.css switches that inner
structure off so a pop-up lays out its own children). Look and size come from `data-variant` (space-separated, combinable); the shell,
backdrop (night ink at 78%), hard shadow and open animation are in `theme/dialog.css` and nowhere else. Behavior (backdrop click, Escape
confirm, Turbo frame, focus return) stays in `modal_controller.js`: `showModal()` is the native part.

    <%# project card %>      <dialog class="dialog" aria-labelledby="t" closedby="any" data-controller="modal" data-action="click->modal#backdrop cancel->modal#cancel close->modal#closed turbo:before-cache@document->modal#reset">...</dialog>
    <%# full-screen sheet %>  <dialog class="dialog" data-variant="sheet" ...>   (Settings, orders; add "staff" for the orange edge)
    <%# top-hanging sheet %> <dialog class="dialog" data-variant="goal" ...>    (goal, team "goal crew", boosts, quests, ship)
    <%# wide question %>     <dialog class="dialog" data-variant="guide" ...>
    <%# see-through item %>  <dialog class="dialog" data-variant="item" ...>
    <%# survey sheet %>      <dialog class="dialog" data-variant="orpheus" ...>

The close button is the round close button, the button part's named variant `data-variant="close"` (`shared/_dialog_close`; its look is in `theme/button.css`, with the site focus ring). Its position (corner, flex item in a sheet band, inside the team picture) is the placement stylesheet `app/assets/stylesheets/dialog.css`; over the team picture the focus ring is drawn inside the button (`outline-offset: -3px`, a documented placement rule there). Pop-ups outside the dashboard package still carry `data-variant="ghost"` plus the hook class `.shop-sheet__close`; the theme gives that class the same look until they switch to `close`.
The close button is `.btn.shop-sheet__close[data-variant=close]` (the round ghost button; its look is the button theme, only its placement is in the stylesheet) (`app/assets/stylesheets/dialog.css`).
The pop-up's own frame rules in `theme/dialog.css` are unlayered and wrapped in `:where()` (zero weight): they beat the site's layered rules (`.stack > *`) like the old unlayered `.modal` did, and any unlayered site rule still beats them. Variants `settings`, `orders`, `staff`, `goal`, `boosts`, `quests`, `crew`, `ship`, `item` replace the old `.modal--*` classes in CSS; the classes stay on the elements only as hooks for JS, tests and the screenshot manifest.

## How to use tabs

A plain tab set is Basecoat's: wrapper `.tabs`, a `[role=tablist]` with `[role=tab][aria-controls]` buttons, and the `[role=tabpanel]`s as
direct children; render `aria-selected="true"` and the other panels' `hidden` on the server. basecoat.js does selection and the arrow keys.
The sliding pill (admin review) is the named variant: `<div role="tablist" data-variant="pill">`; the pill reads `aria-selected` in CSS.

    <div class="tabs" data-controller="tabs"><div role="tablist" data-variant="pill"><button role="tab" aria-selected="true" aria-controls="a">A</button><button role="tab" aria-selected="false" tabindex="-1" aria-controls="b">B</button></div><div role="tabpanel" id="a">...</div><div role="tabpanel" id="b" hidden>...</div></div>

## How to use toast (bcp2/menus)

Kind `toast` is on (kinds/toast.css, theme/toast.css). Every Rails flash is a Basecoat toast, server-rendered by the layout inside the `.toasts` list
(top center, fixed). basecoat.js starts the timer from `data-duration` and `toast.close()` plays the leave animation and removes it;
`controllers/toasts_controller.js` only adds `data-ready` (script running: animate in, dashboard offset), unhides the dismiss cross, closes all on the
`toasts:dismiss` window event and moves the list to the end of `<body>` (the old toasts' Tab order).
`data-category`: `notice` blue, `error` pink (alert, announced assertively: `role="alert"`), `warning` yellow, anything else the pale card.
Durations: 5 s notice and info, 9 s alert and warning, 15 s when the message holds a button.

    <div class="toasts" data-controller="toasts" data-action="toasts:dismiss@window->toasts#dismissAll">
      <div class="toast" data-category="notice" data-duration="5000">
        <div class="toast-content" role="status" aria-atomic="true"><section>Saved.</section>
          <footer><button type="button" class="btn" data-variant="bare" data-size="icon-sm" aria-label="Dismiss message" hidden data-toasts-target="dismiss" data-action="toasts#dismiss"></button></footer></div></div></div>

Not inside Basecoat's `#toaster`, on purpose. Its script (vendor/javascript/basecoat.js) stacks toasts in a collapsing pile, marks every toast but the
newest `inert` (`s.inert=c` with `c=l>=3||!o&&l>0`: a button in an older toast stops working, and the message is no longer announced), pauses timers on
hover and adds swipe to dismiss; the site's toasts were a plain list of live buttons on fixed timers. `.toast` elements outside `#toaster` still get
their timer and close(). A `.toast` that must never be timed (the styleguide samples) carries `data-toast-static data-toast-initialized="true"`; one whose clock belongs to a controller (the "Now on <project>" notice) carries `data-toast-static` and `data-duration="-1"`.
The toast's dismiss cross is the button variant `data-variant="bare"` (no fill, takes the toast's ink); the cross itself is drawn in theme/toast.css.
`notyf__toast` stays on each toast as a deliberate custom hook with no CSS: the screenshot harness (`shoot.py`) masks it and waits for it to leave the page, and the harness is not ours to edit. Notyf is gone (importmap, vendor). The wrapper of a button after the sentence is `.toast__action`; the white button inside a live toast is scoped to `.toasts[data-ready]` (the no-JavaScript card keeps the plain pink button, as before). Nothing clears the list before Turbo caches a page, so a toast still showing when you leave comes back on Back, as the Notyf one did.

## Custom parts that stay (bcp2/menus)

- Gear (account) menu, `layouts/_account_menu` + `account_menu.css` + `account_menu_controller.js`: a native `<details class="account-menu">`, kept. Two ports
  were weighed in writing. (1) The full Basecoat dropdown-menu needs a `:scope > button` trigger and a `[data-popover]` panel; without JavaScript it does not
  open at all (the dashboard's gear is the only way to Settings and Sign out), Tab closes it instead of walking the items, Escape always refocuses the
  trigger, and items take focus through aria-activedescendant. (2) The hybrid (details trigger, Basecoat panel and items) cannot carry the `.dropdown-menu`
  class: its init looks for a `button` trigger, logs a console error for a `summary`, and `.dropdown-menu` is `inline-flex`. Without the class the Basecoat
  panel is only `[data-popover]` (theme/popover.css), which brings a no-border white surface (the gear has a 2px border and radius), an accent hover tint and
  `outline: none` on focus (the gear's hover is the raised cream and keeps its 3px focus ring). Taking it means overriding almost all of it, and the focus
  ring is a house rule. So the menu keeps its own panel and items; the controller already has Escape, arrow keys, Home and End. Applied from RULINGS rule 4: the
  panel's shadow is the popover's hard shadow instead of the soft one. The same classes also build the dashboard's project switcher (another package).
  Measured, not only reasoned (2026-12-16, headless Chromium, the vendored basecoat.js on a minimal `.dropdown-menu` page): with JavaScript off a click
  leaves the panel `aria-hidden="true"` (it never opens); with JavaScript on, one Tab from the open trigger closes the panel (the init closes it when focus
  leaves the trigger on Tab, so Tab cannot walk the items), and Escape closes it and always refocuses the trigger. The gear works in all three ways today, and
  RULINGS rule 4 says nothing that worked before may stop working, so the full part is not allowed without the owner's ruling. A no-JavaScript fallback cannot be
  added to the part, because the panel's open state is only `aria-expanded`/`aria-hidden`, set by script. Taking the part needs that ruling first (accept: the
  gear needs JavaScript, Tab closes it); the project switcher (another package) shares the same markup classes and would move with it.
- Auto-switch notice (`projects/_auto_switch_toast`): now a real Basecoat toast, the static one: `.toast` with `data-toast-static data-category="notice" data-duration="-1"`
  (basecoat.js starts no timer for -1, so the 15 s clock, the pausing while hovered, focused or a pop-up is open, and Escape stay in `auto_switch_toast_controller.js`).
  Its look is the theme's (theme/toast.css, the `[data-toast-static]` rules, white button inside). What stays custom, and why: the wrapper `.auto-switch-toast`
  (fixed position, under the boss banner on the dashboard) and the dismiss button `.auto-switch-toast__close` (a 44px tap target with a tint on hover and the
  close icon; the toast's own cross is the drawn `data-variant="bare"` button, which is smaller and looks different, and swapping them would change the card), both in
  `stylesheets/auto_switch_toast.css`. The card is not in `.toasts` and does not use its animation (it has its own 160 ms fade).

        <div class="auto-switch-toast" data-controller="auto-switch-toast">
          <div class="toast auto-switch-toast__card" data-toast-static data-category="notice" data-duration="-1" data-auto-switch-toast-target="card">
            <div class="toast-content" role="status"><section>Now on X, because you started coding on it.
              <form class="toast__action auto-switch-toast__back">...<button class="btn" data-variant="cream" data-size="sm">Back to Y</button></form></section>
              <button type="button" class="auto-switch-toast__close" aria-label="Dismiss" hidden data-auto-switch-toast-target="close" data-action="auto-switch-toast#dismiss">...</button></div></div></div>

## Fields (input, textarea, select, checkbox, radio, switch, label, field)

Usage: `<div class="field"><label class="label" for="x">Name</label><input id="x" class="input"><p class="field__hint">...</p></div>`;
`<textarea class="textarea">`; `<select class="select">`; `<label class="label option"><input class="input" type="checkbox"> Text</label>`.
Rails helpers take the class: `f.text_field :a, class: "input"`, `f.label :a, class: "label"`, `check_box_tag ..., class: "input"`.
The theme (`theme/fields.css`) has three blocks (plus the two named variants below, which are not a block of their own): (1) the site look, on every page; (2) the neutral look of
the `/dev/basecoat` showcase (`body.basecoat-ground`); (3) a reset (`all: revert`) of Basecoat's own structure on site pages, so a part adds
nothing the site did not have. The onboarding ground (block 4, `.onboarding-page`) sits on top of the reset and gives the funnel's fields what they have always had.
Named variants (`data-variant` on the control; page rules only place them, never draw their look):

    <%# landing email field: borderless, recessed on a lavender row; size and inset edge stay with the landing page; disabled keeps the row look %>
    <input class="input lc-bar__input" data-variant="recessed" type="email" name="email" placeholder="you@example.com">
    <%# admin snapshot: a textarea or input that reads as plain text until hovered or focused; its page rules draw the border and padding %>
    <textarea class="textarea" data-variant="inline" rows="3"></textarea>
    <input class="input" data-variant="inline" type="url">

Rules that fight the base layer (paragraph margins) live in components.css, not the theme (the theme layer ranks below base).
The range script belongs to kind `slider` (`basecoat_loader.js`), so the site's custom sliders are not touched while fields is on.
File, color and range inputs and the page-specific inline editors have no Basecoat part and stay as they were.

## Onboarding ground (bcp2/entry)

The sign-up funnel and the YSWS import pages (they render its frame) carry `.onboarding-page`. It is a named ground like the staff grounds: the theme partials hold its look, the page stylesheets (`onboarding.css`, `onboarding_world.css`, `ysws_import.css`) only place things. The frozen whole-library sheet `onboarding_legacy.css` and every `:not(:has(.onboarding-page))` exception are gone.

| Part | On the ground | Where |
| --- | --- | --- |
| button | primary + `data-size="lg"` is the blue flat Continue (display type, no edge, 150ms fade, white hover and press text, navy 3px focus ring, off-state a pale face with muted text and no arrow); every primary there takes the one-step blue hover and press; `.btn` keeps one line, no shrink, no text selection | `theme/button.css` |
| fields | white fill and tan (`--color-border`) edge, danger edge when invalid; label is a 14px one-line flex row; input 36px min, quick color and ring fade; field children full width | `theme/fields.css` |
| badge | one line, clipped, centered, 20px (the prize cards' Sale tag) | `theme/badge.css` |
| option rows and picture cards | onboarding ground rules: row min-height 4.25rem and 12px block padding, 18px row names, card padding, 16px (14px under 40rem) card names with a one-line note, card art with no padding or fill, YSWS big choice cards (9rem, 24px padding, large radius) and ship cards, 120ms hover fade and 150ms pick fade (motion allowed only) | `theme/option-rows.css` |
| "See all" disclosure | `<details class="prize-more" data-variant="more">`: the summary is a bold underlined text link that goes once open (the page only spaces it) | `theme/option-rows.css` |
| button, strip and wrap | `data-variant="strip"` (Sign in), `data-wrap="text"` (a label that wraps and centers: YSWS "Nevermind"); ground buttons stay 36px tall, sink 1px when pressed, do not fade inside a dialog, and fade with `ease` (a badge on the ground: 150ms on Basecoat curve) | `theme/button.css` |
| pill toggle | a 4px hard edge under each pill (tan at rest, pink picked) and row room for it | `components.css` (`.onboarding-page .toggle__*`) |
| picture card as a `<button>` | `button.option-card` drops the browser's button chrome (YSWS import picks) | `theme/option-rows.css` |

Snippet (unchanged markup): `<button class="btn" data-variant="primary" data-size="lg">Continue</button>` inside `.onboarding-page`.

### Custom parts (onboarding), kept as they are
- Hold-to-sign slab `.slab-btn` (pledge): the owner's one raised button, no Basecoat button lifts over a fixed base.
- Pledge block (`.pledge*`): a ceremony, not a form.
- World art and scene (sky, hills, trail stones, boss and prize pictures, confetti): art.
- Slider (`.slider*`, `onboarding_world.css`; the dashboard goal slider shares it, so a move would need identical pixels on both and is left as is): Basecoat's slider is not the site's stepped, labeled one.
- Option rows and picture cards (`theme/option-rows.css`): a Battletown part with no Basecoat equivalent.
- Transitions between steps (`onboarding_transition_controller.js`, `.transition*`): animation, not a part.
- Info illustrations (`.info__*`): art.
- Prize dock and top strip layout (`.onboarding-dock`, `.onboarding-top`): fixed placement.

## Landing page (bcp2/landing)

The landing page keeps its look to the pixel; its controls are Basecoat parts with named variants (all read the landing's own `--lc-*` colors with fallbacks, so they also render in `/dev/styleguide`, section "Landing parts"). Page rules only place them.

| Part | Variant | Where | Snippet |
| --- | --- | --- | --- |
| accordion (kind switched on with a theme partial, `theme/accordion.css`) | `data-variant="faq"` | the FAQ | `<div class="accordion" data-variant="faq"><details name="g" open><summary><span>Question</span><%= icon "chevron-down", size: 24 %></summary><p>Answer</p></details></div>` (keep `name`: the browser closes the others; Basecoat's script does the same) |
| card | `landing` (FAQ and proof card), `landing-step`, `landing-media` | cards on the sky: white, lavender hard edge | `<div class="card" data-variant="landing">...</div>` |
| badge | `chip-blue`, `chip-pink`, `chip-yellow` | colored words inside a step title (takes the title's type) | `<span class="badge" data-variant="chip-pink">damage</span>` |
| badge | `sale`, `sale-tiered` | the sale tag on a prize | `<span class="badge" data-variant="sale"><s>40 hrs</s> <strong>30 hrs</strong></span>` (the page sets position, left, top, translate) |
| alert | `referral` | "Welcome from X!" banner | `<p class="alert" data-variant="referral" role="status">...</p>` (the page floats it at wide widths) |
| input | `recessed` (now also the type, inset edge, placeholder and focus ring) | the hero email box | `<input class="input" data-variant="recessed" type="email">`; the page sets width and size (they scale with the hero) |

Note: a rule in a theme partial sits in a cascade layer, so an unlayered page rule beats it. `landing.css` used to reset `padding: 0` on every `p` and heading, which would have erased a part's padding; it now resets padding on lists only.

### Custom parts (landing), kept as they are
- Raised slab call to action `.slab-btn.cta` (hero, dock, sign-in): the owner's one raised button; no Basecoat button lifts a face over a fixed base.
- Count tab `.lc-pill` under the button: a shape butted to the button, not a status badge.
- Dock `.lc-dock` (fixed navy bar, slides in and out by `landing_dock_controller.js`): no toast, dialog or card fits a fixed action bar.
- Sale banner `.lc-salehead`: a rotated pink promo sticker, not a message.
- Painted hero, boss, prize stickers (die-cut SVG filter), hand-drawn scribble arrows, sticker fan, event photos, footer hills and flag, the tagline outline text, the style 3 scribble on a sale tag: art.
- Count in the call to action `.cta__count`: a blue number pill inside the slab button's label (its own inset shadow, sized in em with the button's text); it is part of the custom slab CTA, not a status badge.
- Content type inside the landing cards (`.lc-step__title`, `.lc-step__body`, `.lc-step__n`, and in the preview-only example card `.lcl-proj__shot`, `figcaption`, `b`, `span`): the fonts, sizes and colors of the copy and the picture rounding stay in the landing stylesheet. The card chrome (fill, radius, edge, padding) lives in the `landing`, `landing-step` and `landing-media` variants.
- Footer links, `.lc-hero__more` (preview only), `.lcl-label` and `.lcl-sale` (preview only): plain links and decoration, no button look is drawn.
## Shop, orders, merch, plinko (bcp2/shop)

Named variants added (their look lives in the theme or components.css, never in shop.css):

- Button `data-variant="tint"`: the round, icon-only back arrow (Armoury, sticker claim page); the same tint as the gear in account_menu.css.
  `<%= link_to path, class: "btn shop-hud__back", data: { variant: "tint" } do %><svg ...></svg><% end %>` (`.shop-hud__back` only stops it shrinking in the row).
- Button ground "prize card" (`theme/button.css`): any `.btn` inside `.shop-item` keeps a pink edge when primary and stays readable (cream tint, full opacity) when disabled.
- Badge status marks (`theme/badge.css`): `.badge.shop-status.shop-status--<status>` adds the mark in front of the word and the dashed/dotted border. The class names are the named variant and stay as test hooks; admin lists use them too.
- Option row `data-variant="choice"` (components.css): the bordered radio row of an item's or order's choices; picked = pink edge + surface fill.
  `<label class="label option shop-options__choice" data-variant="choice" for="id"><input type="radio" class="input" id="id" name="g"><span>Large, +5 coins</span></label>` (picked = the radio is checked; no JS class).
- - Badge `data-variant="verify"` (`theme/badge.css`): the one-line "Coins locked until you verify your identity" pill (was `.verify-line`, `.verify-line__link`, `.verify-line__info`). A div or p, so it can hold the link and the hidden "Check again" form; the link is a direct child `<a>`, the round (i) is `[data-mark]`. `.verify-line` stays on it as a test hook only.
  `<p class="badge verify-line" data-variant="verify">Locked while Hack Club checks your identity</p>` and `<div class="badge verify-line" data-variant="verify"><a href="...">Coins locked until you verify <span data-mark aria-hidden="true">i</span></a></div>`
- Alert `data-variant="inherit"` (`theme/alert.css`): the info look, text in the surrounding color instead of the blue ink (was a `.profile__note` page rule). `<p class="alert" data-variant="inherit" role="note">...</p>`
Button ground "prize card" use: nothing to add to the button. Put a normal `.btn` (default, `data-variant="primary"` etc.) inside a `.shop-item` card (`<div class="card shop-item" data-variant="chunky">`) and the ground gives the pink edge and the readable disabled look.
- Progress `data-variant="prize"` (`theme/progress.css`): the Armoury pop-up price bar. `<progress class="progress" data-variant="prize" max="30" value="12">12 of 30</progress>`; inside a `.shop-sheet__price--done` wrapper the fill turns green (the option picker toggles that class).

Custom parts that stay (no Basecoat part fits): the Armoury shelf tile and price tag plate (`.shelf*`, `.item-tag*`, painted game art with clip-paths); the sale banner (painted sign); the item pop-up stage, glow and photo (`.item-sheet*`) and the sticker art (`.sticker-art*`); the hold-to-redeem slab (`.redeem*`, a charge-up mechanic with shake and burst); the merch day dots (`.merch-day*`, a 7-state glyph display); Plinko (canvas) and its leaderboard list (`.plinko__list`, a counter-numbered list with a highlighted row); the prize price pill (`.shop-item__price`, shared with dashboard pieces); the order and merch definition-list rows (`.shop-sums`, `.shop-timeline`); the address preview (`.address-preview`, a dashed-outline "this is where it will go" box: a card has a solid cream edge and a shadow, an alert has a status mark, neither is a dashed preview, and the look is used in one place); plain tiles that are placement only, not parts: `.shop-order__art` and `.merch-item__emoji` (a round tinted emoji holder, 3.5rem and 3rem; an avatar part would add an image contract these emoji do not have), `.shop-item__art` (a white rounded photo ground), `.shop-lock` (a width-limited grid for the locked-shop message); the "Check again" and "Try again" plain links (`.address-step__again`, bare `link_to`) stay as links until the owner picks one of four button looks (open pick in changes/shop.md).
Cancel order keeps the native `confirm()` (owner ruling pending).

## Settings, profile, feedback, NPS, static pages (bcp2/settings-misc)

Named variants added (each replaces page rules that restyled a shared kind; the page keeps placement only):

| Part | Markup | Copy-paste |
| --- | --- | --- |
| switch | `input.input[type=checkbox][role=switch]` (fields theme; was `.settings-switch`) | `<input type="checkbox" class="input" role="switch" name="x">` |
| badge size `lg` | the "Saved" status line (was `.settings-saved`) | `<p class="badge" data-variant="success" data-size="lg" role="status">Saved</p>` |
| button `text` (and `text`+`sm`) | underlined bold link-style button (was `.nps-bubble__skip` and the survey sheet's Change button) | `<button type="button" class="btn" data-variant="text">Change</button>` |
| alert `destructive-outline` | red 2px outlined inline error (was `.nps-sheet__error`) | `<p class="alert" data-variant="destructive-outline" role="alert">Say something first.</p>` |
| card `stat` | small outlined number tile (was `.profile__stat` look) | `<div class="card" data-variant="stat"><dl>...</dl></div>` |
| textarea `compact` | 5rem minimum height (was `.nps-sheet .textarea`) | `<textarea class="textarea" data-variant="compact"></textarea>` |
| button `close` | the one close button of every pop-up: the round ghost button on a cream face (was the `.shop-sheet__close` look rule in dialog.css; placement stays there) | `<button type="button" class="btn shop-sheet__close" data-variant="close" aria-label="Close"><%= close_icon %></button>` |
| badge `score` + `disc` | the survey's "Your score" chip: a cream pill with a hard edge, and a round blue number disc inside it (was `.nps-chip`, `.nps-chip__num`) | `<p class="badge" data-variant="score">Your score <strong class="badge" data-variant="disc">8</strong></p>` |
| card `panel` / `panel-white` | the large sheet for a page section or form, cream or white (was `.panel`, `.panel--white`); `.card-narrow` only places it in a 42rem column | `<article class="card card-narrow" data-variant="panel-white">` |
| card `plate` | translucent cream sheet over a painted scene (was `.feedback` look); the page keeps max width and margin | `<div class="container card feedback" data-variant="plate">` |
| option `option-setting` | one setting of the Settings page, a bordered row, ticked = tinted (was `.notification-settings__item`; theme/option-rows.css) | `<li class="option-setting"> switch + label </li>` |
| option `option-score` | one number of the feedback page's 1 to 10 question, a radio in a bordered box, picked = blue (was `.feedback__choice`; theme/option-rows.css) | `<label class="label option-score"><input class="input" type="radio"><span class="option-score__number">7</span></label>` |
| sheet title band | the blue paper-cut band with the royal edge on `.settings-sheet__head` and `.nps-sheet__head`, one rule in dialog.css (was written in settings.css and nps.css; not in the theme, whose house rule is no gradients); the pages keep only its layout | automatic |

Custom parts that stay (no Basecoat part fits): Orpheus mascot, speech bubble, confetti canvas and the sheet head art (painted game art); the NPS score boxes (`.nps-scale__box`, raised press physics); the option parts `option-setting` and `option-score` (Battletown's own, in theme/option-rows.css next to the onboarding option rows and picture cards: Basecoat has no option row or radio card; they differ from the shop choice rows in radius and padding, an open pick); the profile ship list and empty lines (`.profile__ships`, `.profile__empty`, placement of plain lines, not an empty state); the avatar (`.avatar`: a generated initial or Slack picture in a 12-color palette, 2.5rem and 5rem, used by the dashboard's stage fighters and the team picture too; Basecoat's avatar is an image or fallback span at 24, 32 and 40px with its own group and badge slots, so neither its sizes nor its markup fit, and the kind stays held back); the Orpheus skip button placement (`.nps-bubble__skip`, a button inside the painted bubble) and the sheet titles (`.settings-sheet__title`, `.nps-sheet__title`, heading type for the title band, which is itself a dialog.css look rule on the blue gradient); flame, prize and sticker art.

## Rebuild / upgrade

`bin/rails tailwindcss:build` builds both entries. After upgrading Basecoat: replace the vendored files, `bin/rails basecoat:split`,
rebuild, check `/dev/basecoat`, and update `vendor/basecoat/VERSION`.

## Gotchas

- Theme variables (`--accent`, `--border`, ...) are set on `<body>` and resolve against body's tokens. A part inside a section that
  overrides a site token (onboarding's own `--color-bg`) does not see that override in the Basecoat variables.
- The browser still applies the site's own `role="menuitem"`, `role="tab"` and similar: theme rules for those roles must stay under
  the part's own root (`[data-popover]`, `.tabs`), never `.basecoat [role=...]`.
- basecoat.js attaches to a kind only when that kind is on (`<meta name="basecoat-kinds">`): a part of an off kind renders unstyled
  and unscripted. Switch the kind on first.

## Layer note for cards, badges, alerts, tables, progress and empty states (bcp/surfaces)

Their themes are written in the site's own `components` layer (where the legacy rules were), so they rank against the site's p, h, a and `.dl` rules as before. `app/assets/tailwind/application.css` is linked first, so its `@layer` line now also declares the site's layer names (`reset, base, layout, components, utilities`) in the order the stylesheets build gives them; without that, `components` would be created below `base`. The button branch adds its own layer name to the same line: merge the two by keeping the order `layout, battletown-button, components`. Structure-file leaks that the legacy rules never had are put back with zero-specificity `revert` rules (not on onboarding pages, whose frozen whole-library CSS keeps its leak); note that Tailwind's `border-b` also sets a border style, so a width `revert` alone leaves a solid border.


## /dev/basecoat keeps Basecoat's own look for these kinds

The six site themes (card, badge, alert, table, progress, empty) are scoped with `:where(.basecoat:not(.basecoat-ground))`, so they skip the standalone showcase. `showcase.css` imports `showcase/<kind>.css` after each kind: Basecoat's Vega slice plus the showcase's own baseline theme. The page looks as it did before the port.


## Dashboard stage (package bcp2/dashboard)

Named variants added (all in the theme partials; the dashboard page rules only place the parts):

| Part | Variant | Look | Snippet |
| --- | --- | --- | --- |
| button | `data-variant="row"` | the next-step button of the band: pink, slim full-width row (44px, full radius, label and arrow). Width and alignment stay with `.stage__next .next-step__row` | `<a class="btn next-step__row" data-variant="row">` |
| button | `data-variant="pill"` | the same row as a content-wide pill in the display type (v2 band, ship spot); font 1.0625rem under 64rem | `<a class="btn next-step__row" data-variant="pill">` (the `_next_step` partial takes `pill: true`) |
| alert | `data-variant="notice"` | the cream Slack notice in the band: flex row, tight padding, soft cream edge, soft card shadow; a `.btn` inside keeps its own label color; inner text `.alert-text` | `<aside class="alert stage__toast" data-variant="notice"><div class="stage__toast-words"><h2 data-title>..</h2><p class="alert-text">..</p></div><a class="btn" ...>` |
| badge | `data-variant="streak"` | the yellow, tilted streak multiplier chip | `<span class="badge stage__multiplier" data-variant="streak">` |
| badge | `data-size="sm"` | a small status badge set in a title: body type 13px, tight padding | `<span class="badge cal-badge" data-variant="success" data-size="sm">` |
| button | `data-variant="text"` | quiet underlined navy text button in body type, underline thickens on hover ("Not now" in the ship prompt) | `<button class="btn" data-variant="text">Not now</button>` |
| badge | `data-variant="today"` / `"today-cell"` | the "today" tag hung under today's week tile (pointer up) / the small tag on today's calendar cell; the page places them | `<span class="badge week-day__tag" data-variant="today">today</span>` |
| badge | `data-variant="due"` / `"missed"` | the pill beside a ship-bar step; missed is neutral navy-grey | `<span class="badge ship-mark__due" data-variant="due">due</span>` |
| badge | `data-variant="date"` | the day the pace slider lands, in a chip | `<b class="badge cal-goal__date" data-variant="date">` |
| card | `data-variant="tile"` / `"tile-sm"` / `"tile-chart"` | cream tiles with a hard cream-edge lift: 28px corners and 5px lift (ship rewards) / 16px and 3px (prize tile) / 18px and 5px (pace chart). Page rules keep padding and inner layout | `<li class="card ship-reward" data-variant="tile">` |
| card | `data-variant="note"` | cream box with a 2px line all round, no lift (reviewer to-dos) | `<div class="card changes-todos__box" data-variant="note">` |
| progress | `data-variant="slim"` | 12px pink bar, no rim, faint ink track (prize tile in the calendar) | `<progress class="progress" data-variant="slim" max value>` |
| progress | `data-variant="plate"` | the free-sticker bar inside the blue plate under the gear: a full pill (radius and height from the page's `--chip-radius` and `--chip-pad`), navy track, white fill, no rim | `<progress class="progress" data-variant="plate" max value>` |
| empty | `data-variant="plain"` | words on the scene with no box ("A boss is on its way.") | `<div class="empty" data-variant="plain"><header><p>..</p></header></div>` |
| card | `data-size="sm"` (existing) | the "link your project" card in the band: 16px padding | `form_with ..., class: "card ...", data: { size: "sm" }` |

Deleted: `.stage__cta[disabled]` (no view ever rendered a disabled next-step button).

### Custom parts kept in the dashboard stage (and why no Basecoat part fits)

- Scene and boss: the arena, fighters (and their hover card `.stage__tip`, built in ERB and in `boss_fighters_controller.js`), the boss HP bar and its preview tip, plates: game art.
- Goal bar (v1) with ticks and marks, ship bar (v2) with its marks, `due`/`missed` pills and the "now" marker: chart annotations positioned by `goal-mark`; the stripes and rim are the bar's look.
- Goal slider (`.slider`, native range under a custom track and thumb): Basecoat has no slider part for this look.
- The raised slab Ship button `.slab-btn.ship-cta`: house-ruled custom (RULINGS rule 3).
- Streak chip, gear and quests opener skins, week day tiles, prize cell, calendar day cells, sticker plates: the game's cream tile and corner family (a button or card part would lose the tilt, lift and states). Open pick: one tile variant would need the lifts and radii unified (not pre-approved).
- The quests count (`.stage__quests-count`, a green number on the corner of the quest opener): part of the quest button, which is custom by ruling; its look lives in quests.css with the button.
- The calendar panel: a non-modal `section[role=dialog]` (open pick: do not make it modal); its shadow is now hard.
- The coin tag (`.stage__coins`, dashboard_v2.css): the painted coin tag shared with the Armoury (a painted image with a number on it, not a badge).
- The calendar grid (`table.cal-grid`, dashboard_v2.css): a month grid of tappable day cells with tilt and states; Basecoat's table part is rows of text data, so it would lose the cell look (inventory TB1: custom keep).
- The invite slot "+" (`.stage__slot`, dashboard.css): a dashed empty-seat tile in the team strip, drawn like the seats around it; not a button look.
- The dev strip (`details.stage__dev` and its summary, dashboard.css): a dev-only native disclosure with its own strip look; it is not shown to players.
- The "Edit project" link (`.stage__edit`, dashboard.css): a small text link set into the stage scene beside the project name, not a button.
- The fighter hover card `.stage__tip` and the boss-bar tip: Basecoat's tooltip is text only.


## Dashboard pop-ups, quests, team, tour, notifications (package bcp2/dashboard-dialogs)

Named variants added (theme partials; the page rules only place them):

| Part | Variant | Look | Snippet |
| --- | --- | --- | --- |
| badge | `data-variant="tier-easy"` / `"tier-medium"` / `"tier-hard"` | the quest difficulty pill (cream / navy / pink, hard 0.15rem edge underneath, body type, takes the surrounding line height). Emitted by `quest_tier_pill` | `<span class="badge" data-variant="tier-hard">Hard · +15%</span>` |
| button | `data-variant="copy"` | the pink Copy button inside the team pop-up's link field: small, hard inset pink edge, radius = the field's radius less `--field-pad` (set by the page), min width 5.5rem; disabled is the standard 55% | `<button class="btn crew-invite__copy" data-variant="copy">Copy</button>` |
| button | `data-variant="close"` | the round pop-up close button: cream face, navy cross, no padding, full radius, underline on hover like ghost. Placement is dialog.css | `<button class="btn shop-sheet__close" data-variant="close" aria-label="Close">...</button>` or `render "shared/dialog_close"` |
| button | `data-variant="plate"` | the free-sticker claim link of the dashboard corner: the stage plate shape (`--chip-pad`, `--chip-radius`, `--chip-lift` from the page, the lift fixed at 0.25rem), pink with a hard pink lift, bold small body type, hover tint, 3px-offset focus ring | `<a class="btn" data-variant="plate" href="...">Claim your free sticker</a>` |
| checkbox / radio | `data-variant="compact"` on `input.input` | 20px box instead of 24px (the pace rows of the daily goal pop-up, the to-do ticks of the review changes box) | `<input type="radio" class="input" data-variant="compact">` |
| button | `data-size="choice"` | the big pink button of a two-way question (guide pop-up): 96px tall, 20px label, centered, no wrap; 72px and wrapping on a phone | `<button class="btn" data-variant="primary" data-size="choice">Yes, guide me</button>` |

New partial `shared/_dialog_close.html.erb` (`render "shared/dialog_close", label: "Close the team", action: "modal#close"`; optional `classes:`): the one round ghost close button of a pop-up. The six dashboard pop-ups that carried their own pasted copy use it.
Deleted: the `.quest-tier*` rules (quests.css), `.crew-invite__copy` look rules (team.css), `.guide__form .btn` look rules (dashboard.css), `.tour__foot .btn` min height (the small button is already 44px).

### Custom parts kept in this area (and why no Basecoat part fits)

- The quest ticket `.quest-row`, its green "Set active" button `.quest-row__btn` (and `--on`, `--static`), the "Quests" opener `.stage__quests-open` with its count chip and the quest sheet head: painted game art, kept by ruling (ring, stroked label, drifting stripes).
- Coach marks (`.tour__shield`, `.tour__ring`, `.tour__bubble`, `.tour__arrow`): the ring, shield and window-coordinate placement have no part; the bubble is a small card but its navy 3px edge and pointer arrow are its own. Its two buttons are ordinary button parts.
- Option rows with a bordered, tappable face: the notification rows `.notification-settings__item` and the pace radio rows `.pace-choices__row`. Basecoat has no option row (same open pick as `.option`).
- The quest picker row `.quest-picker__item` (cream row with a hard bottom edge), the admin quest note quote `.quest-checks__note` and the bulk day fieldset `.quest-bulk__day`: list rows and a quote block; no part.
- The team pop-up picture `.crew-invite__art`, the round chips `.crew-invite__chip` (reused by the commit steps), and the link field `.crew-invite__field` (an ellipsis-in-the-middle link, not an input): scene art and a cut text.
- The commit steps `.commit-steps` (a stepper of small chips): Basecoat has no stepper.
- Boost rows `.boost-row` (a button laid out as a row of icon, title, clock and track, over the stage) and boost groups: game HUD. A button part would impose its fixed height, centering and padding on a multi-part row (icon, title, clock, track), so it would reflow; logged as an open pick.
- The sticker-gate locked plate (blue, the stage's chip radius and lift, the same family as the gear and quest opener skins; its bar is the progress variant `plate`). Its unlocked claim link is a button: `<a class="btn" data-variant="plate">` (pink, same shape, hard pink lift).
- `.crew-invite__self` (avatar and name as one bare button): a text-and-face row (avatar plus name), not a button look; a ghost small button would reflow it (open pick in the changelog). Its focus ring is now the site ring.
- `details.multi__more` ("Show all N", the to-do list's fold, the same fold as the Hackatime picker): a plain disclosure with its own toggle row; the accordion kind stays off (a switch-on would touch every disclosure).
- The to-do tick rows `.changes-todos__row` and the quote `.changes-todos__quote` (review changes box): a tappable label row with a compact checkbox and a quoted note with a left rule. Basecoat has no option row and no blockquote.
- The notification time sub-row `.notification-settings__time-row`: a field group indented under its toggle row with a left rule, a layout of the page's own option rows.
- The boost group lists `.boosts__group`, `.boosts__members`, `.boosts__member` (streak, team and commit pop-ups): a titled block of text and a two-column name and state list. Basecoat's item part is held back; these are plain text rows, not controls.
- `details.boosts__paste` (one underlined summary): a plain disclosure; the accordion kind stays off (switching it on touches every disclosure).
## Admin variants (bcp2/admin)

| Part | Variant | What it is |
| --- | --- | --- |
| card | `data-variant="box"` + tokens `cream`, `plain`, `thin`, `cream-edge`, `wide`, `tile` (+ tones `hot`, `alert`, `score`), `data-size="sm"` | the flat 2px-edged staff box: charts and splits (`box`), the waiting tiles (`box tile hot`), NPS answers (`box cream wide ink`), message variant/button/GIF rows, the bulk quest day. Page rules only place it. |
| card | `data-variant="box cream wide ink"` | token `ink`: the box keeps the ground's text color (the admin ink brown) instead of the card's navy. Snippet: `<li class="card admin-nps__comment" data-variant="box cream wide ink">`. Added in fix round 4: the NPS answers had turned navy. |
| card | `data-variant="quest-day"` | a day on the admin quest calendar: the standard card with no shadow. `<article class="card" data-variant="quest-day" aria-labelledby="...">` |
| card | `data-variant="admin-stat"` + `data-size="sm"` | a stat tile: bold small `<dt>` label, big display-font `<dd>` number, a grid with a 0.25rem gap and no outer margin. `<dl class="admin-stat grid"><div class="card" data-variant="admin-stat" data-size="sm"><dt>Answers</dt><dd>12</dd></div></dl>`. Named `admin-stat` (not `stat`) because the shop lane has its own card variant `stat`. |
| empty | `data-variant="line"` | a one-line "nothing here yet" message on a staff page, with the old info-alert look (cream-blue fill, ink text, heavy blue bottom edge, bold, left aligned, 1rem below), not the dashed centered box: `<p class="empty" data-variant="line">No orders match.</p>` (admin analytics, audit, bosses, boss images, messages, orders, merch claims, projects) |
| table row | `<tr data-variant="divider">` | a section row in a table body: one `<th scope="rowgroup" colspan>` in the admin tint, small, left aligned, wrapping (analytics onboarding drop-off): `<tr data-variant="divider"><th scope="rowgroup" colspan="4">Before sign-up</th></tr>` |
| alert | `data-variant="destructive boxed"` | the stand-alone danger box (push stopped): 2px edge on every side, no margin |
| accordion | `data-variant="boxed"` (+ `data-multiple`), `"plain"` + `quiet` / `spaced` | the stuck groups; the cohort and Block Kit disclosures (`theme/accordion-admin.css`) |
| table | `data-variant="cards"` | phone card layout; the old class `admin-table--cards` is gone |
| button | `data-variant="off"`, `data-width="wrap"` | disabled pager end; a long label that wraps inside its row |
| textarea | `data-variant="mono"` / `"code"` | monospace text area (names list; pasted JSON) |

## Custom parts in admin (bcp2/admin: analytics, audit, bosses, dashboard, messages, NPS, orders, quests, projects)

Kept as they are, no Basecoat part fits: the chart drawing and the funnel river (`.admin-chart*` content, `.admin-split*`, `.admin-river*`; SVG drawn by `admin_chart_helper`; their box is the card variant `box`), the Slack message preview (`.slack-*`, must look like Slack), the dashboard stat strip (`.admin-stats`, a row of figures with a left rule), boss art thumbnails and the boss picker preview strip.
The nav "More" `<details>` (layouts/_admin_nav) stays native: it is a disclosure of navigation links that works without JavaScript and keeps Turbo's cache state; Basecoat's dropdown-menu is a scripted action menu (`role="menu"`, `menuitem`) that would mislabel page links and need JS (same reason as the gear menu).
The lazy dashboard sections keep their "Loading..." text link (no-JavaScript fallback that is replaced in a moment); a skeleton would change what is shown (open pick).
Also kept custom in admin: the dashboard boss `<meter class="admin-boss__meter">` (a native meter, the boss HP bar is game art), the two bare file inputs (boss_images/index, quests/_form: a native file picker has no Basecoat part), the nav pills and panel `.admin-nav__link` and `.admin-nav__menu` (admin_dashboard.css: navigation links in a native disclosure, see above), `.admin-notes__item` (a quoted note with a left rule, not a card or an item) and `.admin-flagged-chip` (a bold line with a link, not a badge).

## Admin B variants (bcp2/admin-b: ship review, dev pages)

Every one is `data-variant` on the Basecoat part (tokens combine with a space). Live examples: `/dev/styleguide#admin`. The verdict colors are tokens (`--color-verdict-*` in `tokens.css`; the button theme maps them to `--send` / `--o-ink`...); the README box's two colors are `--color-readme-edge` / `--color-readme-code`. No raw hex is left in `admin.css`.

| Part | Variant | Snippet |
| --- | --- | --- |
| button | `send` + `send-caret` | `<div class="review-split" data-sends="approve"><button class="btn" data-variant="send">Approve</button><summary class="btn" data-variant="send-caret">…</summary></div>` (`data-sends`: approve, changes, reject) |
| button | `outcome` | `<button class="btn" data-variant="outcome" data-outcome="changes" aria-checked="true">` a row of the verdict menu; `disabled` is the struck-through locked row |
| button | `back` | `<a class="btn review-backbtn" data-variant="back">` 3.5rem square corner button (the page only places it) |
| button | `round` | `<button class="btn review-queue__arrow" data-variant="round">` 2.25rem circle with the hard shadow |
| button | `scrim` | `<button class="btn" data-variant="scrim">` dark disc over a screenshot (remove) |
| button | `quiet-icon` | `<button class="btn" data-variant="quiet-icon">` bare muted icon (to-do remove) |
| button | `icon-link` (+ token `empty`) | `<a class="btn" data-variant="icon-link">` 22px icon link in the snapshot; `empty` is dashed and dim |
| button | `data-size="icon"`, `data-width="wide"` | square icon padding; 8rem minimum width (Yes / No) |
| button | `panel`, `panel-danger` | the dev event simulator's buttons on its dark panel |
| button | `toc` | a pill link in the style guide's table of contents (cream, bold body text, no edge) |
| button | `data-width="nowrap"` | a short label never wraps (the shop item table's row actions) |
| badge | `scrim` | `<figcaption class="badge snapshot-tile__tag" data-variant="scrim">Primary</figcaption>` dark see-through pill over a screenshot; the page places it |
| card | `queue` (+ `current`), `ship`, `box thin` + `data-size="sm"` | review queue tile, ship list row, a review check box |
| textarea / input | `inline` | reads as text, edge on hover and focus (snapshot fields) |
| textarea | `row` | a to-do row: wraps, grows, 44px with one line |
| number / checkbox / radio input | `panel` | event simulator controls |
| accordion | `plain` + tokens `bold`, `tap` | the archived option groups and the simulated-time "what it changes" disclosure |
| accordion | `plain readme` | the review checklist's README box: 1px edge, white, bold summary, scrolling body (`theme/accordion-admin.css`) |
| button | `staff-chip` | the footer's Dev login inside its `.dev-only` chip: no fill, no border, the chip's ink, hover shows the chip's edge color |

### Custom parts in admin B (kept, with the reason)

- Review tab pill (sliding), Lapse player, commit timeline, hours slider, lapse split, hours graph: drawn or scripted for this page, no Basecoat part does it.
- Screenshot tile grid and drop tile, README box inner (`.readme-inline__body`: a scrolling body for rendered Markdown; the box itself is the accordion variant `plain readme`), shop preview chunky card, staff frame: layout of this one page.
- Review bar shell (`.review-bar`): the floating bar (fixed to the bottom, a surface, a 1px edge, a large radius, a hard shadow) that holds the verdict controls and the note. It is a page-sized docked panel with its own corner geometry (`--bar-r`, `--bar-inner`, which the send button and the note field read to stay concentric), not a card that sits in a flow; the card part has no fixed-dock, concentric-corner variant, so it stays custom.
- Snapshot warning mark (`.snapshot-warn`, ships/_snapshot): a focusable danger-colored icon with a hover title, not a badge (no fill, no text) and not an alert (no box); Basecoat has no bare icon-with-tooltip part and its tooltip script would replace the native title.
- Telescreen link (`.snapshot-telescreen`, the labeled form from `telescreen_link` in ships/_checklist; the icon-only form is already the `icon-link` button): an inline text link with an icon, dimmed until hovered; Basecoat has no inline-link part (a `.btn` link variant would add the button box and the tap size).
- Staff-chip button (`data-variant="staff-chip"`, button theme): the footer's Dev login button, which takes the tint and ink of its `.dev-only` / `.admin-only` chip. The old rule for a `.btn` that was itself the staff element (pill radius) had no user and is deleted.
- Character counter field ground (`.limit-field`, theme/fields.css): while the count shows, the field's right padding makes room for it; the count itself is drawn in admin.css.
- Outcome menu (`.review-split__list`) and the link popover (`.snapshot-popover`): hand-built `<details>` menus that need no JavaScript and keep the page's position; Basecoat's dropdown-menu and popover scripts would move focus and positioning (open pick). Their shadows are hard now.
- Simulated-time chip (`.simtime-chip`, with its link): it is the staff frame (`.admin-only`, staff.css) that every staff-only box shares, not an alert: the frame owns the fill and edge, the chip adds only its fixed placement and a hard shadow, and its link is an inline text link (Basecoat has no inline-link part). Its dashed section divider (`.simtime-frame__section + ...`) is the one dashed rule in admin (open pick: solid like the other dividers?).
- Review-page field ground (`.review-page :is(.input, .textarea, ...)` and `.review-bar .textarea` in theme/fields.css): one named ground for the review page, flat controls, text areas that grow, concentric corners in the bar. It is keyed on the page ground class rather than on each field because the fields come from shared partials the review page includes.
- Outcome menu (`.review-split__list`) and link popover (`.snapshot-popover`) draw their own surface (a 1px edge and a hard shadow). Basecoat's popover surface has no edge and a 0.25rem tinted shadow, so switching would restyle both (visible, in no manifest shot): open pick, see the changelog.
- Quest note (`.snapshot-quest__note`, ships/_snapshot and _checklist): a quoted player note with a left rule and a tint; not an alert (no edge, no icon) and not a card, the same kind as `.admin-notes__item`.
- Reviewer avatar ring (`.review-queue__holder .avatar`, `.ship-card__holder .avatar`): sizes the shared avatar for a queue tile or a list row; a placement and size of the shared part, kept in the page because the two sizes are used nowhere else.
- Character counter (`.limit-field`, `.limit-field__count`, ships/_checklist): a count drawn inside the corner of a field, switched on by script; Basecoat has no counter part.
- `.admin-dl` (ships/show, the tutorial guard): a key/value grid next to `.dl.dl--key-10`. It differs in two places (it aligns rows on the text baseline and does not collapse to one column on a phone), so merging would move pixels (open pick, see the changelog).
- Event simulator shell, `.slab-btn`, `.sg-*` style guide furniture, `/dev/basecoat` (keeps Basecoat's own look).
## Projects (bcp2/projects)

Named variants this package added. Page stylesheets (projects*.css, project_entry.css) only place these parts; they no longer draw them.

- Button grounds (`theme/button.css`): "pale ground" (a cream or secondary `.btn` inside `.ov-list` or `.edit` takes the pale-blue face, and the cream face on the row of a picked radio),
  "open row" (the edit header's next step steps back to pale blue while a row is open), `data-variant="scene"` (the quiet "All projects" button on the painted band; an optional `<span class="btn__count">` after the label gets the bold small body-font count).
- Card (`theme/card.css`): `data-size="list"` (the card of a list of rows; sets `--radius` and `--pad`), `data-size="rows"` (hairline rows, small block padding),
  `data-variant="mini"` (a white card inside another box), `data-variant="pane"` (the pale-blue open row inside a card).
- Alert (`theme/alert.css`): `data-variant="callout"` (the "Is this yours?" box: roomier, large corner).
- Badge (`theme/badge.css`): `data-variant="name"` (a Hackatime project name: outlined, mono, wraps; bold inside a mini card). The `chip-name` class stays on the element only as a test hook.
- Button (`theme/button.css`): `data-variant="toast-close"` with `data-size="icon"` (the cross inside a colored toast: no fill, the toast's ink, a white tint on hover, an inset ring in that ink).
- Disclosure row (`components.css`, `.disclosure__summary`): `data-variant="fold"` (edit-page folds), `"more"` ("Show N more" / "Show fewer", on a summary or a button).
- Label (`theme/fields.css`): `.label[data-variant="option"]` (tappable row in the Hackatime dropdown) and `"option-card"` (the dashboard's inline list row, with ticked and keyboard states).
- Fields (`theme/fields.css`): `summary.input[data-variant="dropdown"]` (the closed face of a native `<details>` dropdown, with `aria-disabled="true"` as its switched-off look),
  `data-variant="option"` on a checkbox or radio inside a tappable option row, and the slanted placeholder of `.projects-form` fields.

```erb
<section class="card" data-size="rows">...</section>            <%# rows card %>
<div class="card" data-variant="pane">...</div>                  <%# open row panel %>
<section class="alert" data-variant="callout">...</section>
<summary class="input" data-variant="dropdown">Choose projects</summary>
<%= check_box_tag "x[]", v, false, class: "input", data: { variant: "option" } %>
<%= link_to "All projects", path, class: "btn", "data-variant": "scene", "data-size": "sm" %>
<span class="btn__count">3</span>                                 <%# inside a scene button, after the label %>
```

Custom parts that stay in this area (no Basecoat part fits, pixels and code untouched):

- Hackatime multi-select (`multi_select_controller.js`, `details.multi__box`): a native `<details>` that works open with no JavaScript, with a search box, a live count in its summary,
  Escape that closes only the dropdown (the surrounding dialog stays open) and a "nudge" on the disabled reason. Basecoat's combobox/popover would change the no-JS fallback and the keys.
- Project switcher menu on the dashboard band (`project_switch_controller.js`, `account-menu`): a painted-scene pill that opens upward and flips by room; ported together with the account menu later.
- Edit-page folds (`.edit-summary`, drawn chevron) and `.ov-name` link with its chevron: placement and the chevron glyph only; the summary look is the shared disclosure one.
- Hackatime dropdown panel (`.multi__panel`, `.multi__options` scroll box): a bordered box that opens under the dropdown's face; part of the custom multi-select above, no Basecoat popover (it would change the no-JavaScript open list and the keys).
- `.project-pic` (the project picture tile and its `--sm`/`--md` sizes): an image tile with a fixed width, not a Basecoat avatar (it holds a ship screenshot or a drawn placeholder, square-cornered).
- `.auto-switch-toast` (the one-time "Now on <project>" notice): a fixed-position card wearing the toast look of toasts.css, outside Basecoat's toaster (see "Toasts"); only its close button is a Basecoat button.
- `.edit-row__saved` ("Saved" line that fades out): a status line with its own fade, not an alert; it wears the shared `settings-saved` look.
- `.ov-row` / `.ov-pick` (`projects_overview.css`): a list row with a radio cell, a picked-row fill (`:has(.ov-radio:checked)`, cool ground), a hover fill on the radio cell only and a 120ms fill fade.
  It is a choice row, not a Basecoat `item` (an item has no selected or hover-on-one-cell state, and the whole left cell is the radio's label while the name stays a separate link). The look lives only in these rules, so a second use would be a new named variant of the list card's rows.
- `.edit-row` dividers (`projects_edit.css`): one hairline of `--color-cream-edge` between the rows of the `data-size="rows"` card, dropped on both sides of an open row so its pale panel sits flush. A divider that depends on which neighbor is open is state of this row list, not a card or table look.
- `.project-switch__button` trigger and `.project-switch__item` / `__rule` (`project_entry.css`): the tint, hover/open tint, focus ring and item hover belong to the painted-scene switcher above and move with the account menu port, not before.
- `.dialog .projects-actions` (`projects.css`): the dialog's button row takes the dialog ground and sticks to its bottom edge only on roomy windows; a placement and stacking rule of this form's footer, not a dialog look.
- `.multi__reason--nudge` (`projects.css`): the 3px ring that flashes on a disabled-reason line when its disabled button is pressed; script-driven attention state of the custom multi-select, not an alert.
- `modal_controller.js` and the `data-controller="modal"` projects dialog: the discard `confirm()`, backdrop and frame behavior are kept. The `modal` class on this dialog carried no CSS and is gone;
  other dialogs still carry `modal`/`modal--*` hooks that dashboard.css and shop.css style (not this package).

## Ships and the ship form (bcp2/ships)

Named variants this package added. The page stylesheets (ship_form.css, ships.css) only place these parts (grid areas, margins, sticky, widths); every look is in a theme partial. All are shown in /dev/styleguide under "Ship form variants".

- Button (`theme/button.css`): `data-variant="round"` (the white round back link, 3.25rem, hard 3px edge, no hover tint), `"raised"` (peach face inside the cream edge, the "Change" button of a Done row),
  `"bordered"` (white face, 2px field border: the picker's "Change"), `"upload"` (pink, white label, no pointer events: the call to action inside the drop zone's label), `"submit"` (the big pink Submit; its size and padding come from the grounds `.ship-side` and `.ship-phone-bar`, the phone bar holds it at 1rem on one line below 62rem), `"chip-close"` (the small round cross in a quest chip), `"tile-bin"` (the round navy bin on a filled screenshot tile; the tile rule places it and fades it in).
- Badge (`theme/badge.css`): `data-variant="count"` (pink "3 to do"; `data-zero="1"` turns it green; on a `<button>` it is the phone bar's count and is roomier below 62rem), `"bonus"` ("+10%", white inside a chip), `"coins"` ("about 40 coins"), `"chip"` (the pink quest chip).
- Card (`theme/card.css`): `data-variant="sheet"` (the ship form's white sheet and, with `data-size="sm"`, the "What's left" card: hard 4px cool edge, no heavy bottom edge), `"ring-danger"` and `"ring-warning"` (a 3px ring around a rejected or needs-changes ship's page card).
- Alert (`theme/alert.css`): `data-variant="note"` (warning look, lines after the title a step lighter: the "coins unlock when you verify" note).
- Option row (`theme/fields.css`): `.label.option[data-variant="choice"]` (an answer as a boxed row, navy edge when picked: the tutorial question).

```erb
<%= link_to icon("back", size: 20), dashboard_path, class: "btn", "data-variant": "round", "aria-label": "Back" %>
<button type="button" class="btn" data-variant="raised" data-size="sm">Change</button>
<span class="badge" data-variant="count">3 to do</span>   <%# data-zero="1" when none are left %>
<div class="card" data-variant="sheet">...</div>          <%# with data-size="sm" for a padded side card %>
<p class="alert" data-variant="note" role="note"><span data-title>Title</span> ...</p>
<label class="label option" data-variant="choice"><input class="input" type="radio"> Answer</label>
```

Dead code deleted after grep proved it unreferenced: `.ship-details*`, `.ship-actions`, `.ship-rate`, the five-slot `.ship-images*` rules (only `.ship-images__thumb` is live), `_quest_picker.html.erb` and `.quest-picker__list/item/text/note/desc`, the helper `ship_details_summary`. The classes `ship-pill`, `ship-bonus`, `ship-chip`, `ship-coins`, `ship-submit`, `ship-note`, `ship-result--*` stay on elements only as hooks for tests and the controller.

Custom parts that stay in this area (no Basecoat part fits, pixels and code untouched):

- Screenshot tiles (`.ship-shot*`, `ship_shot_controller.js`): a dashed "Add screenshot" label tile with a hidden file input, and a filled tile with a Replace overlay (whole-tile hit area) and a bin (button variant `tile-bin`) that appear on hover, focus or first tap. Basecoat has no dropzone or image tile.
- Screenshot picker (`.shot-picker*`, `shot_picker_controller.js`): a styled drop zone over the real file input (native control without JavaScript), drag and drop, preview, type and size messages.
- Ship thumbnails (`.ship-images__thumb`, `.ship-shots__*`): a cropped 4:3 picture and its link; shared with the project picture. Not an avatar (fixed aspect crop, square corners).
- Sections (`.ship-item`, `.ship-sheet__open/__done`, `ship_form_controller.js`): the form's own Not done / Done state machine with a row grid; the tick (`.ship-item__tick`), "What's left" list with its ring and fold-away (`.ship-left`, `.ship-ring`), check lines with their spinner (`.ship-checks`). Game-like state animations, not an accordion or item.
- Phone bar (`.ship-phone-bar`): a fixed bottom bar; its children are the badge and button variants above.
- Add quest menu (`details.ship-addquest`, `.ship-add`, `.ship-addquest__menu`): a native `<details>` that works without JavaScript and opens in the flow (the sheet clips overflow, so a floating Basecoat dropdown-menu would be cut off). It closes on an outside click only; Escape and arrow keys are not added (open pick).
- Details list (`dl.ship-dl`): a two-column key-value layout; Basecoat has no description list.
- Reviewer to-do quote (`.reviewer-notes__quote`): a left-bordered quote block.
