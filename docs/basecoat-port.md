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
| `btn--danger` | `data-variant="destructive"` | DONE. Label cream, as before. |
| `btn--ghost` | `data-variant="ghost"` | DONE. Hover: cream fill + underline, as before (not the Basecoat blue tint). |
| `btn--icon` | none | dead modifier, dropped. |
| (the toast's dismiss cross) | `data-variant="bare"` | NEW (bcp2/menus): no fill, no edge, takes the ink it sits on. Used only inside a toast. |
| `.slab-btn` | custom, never `.btn` | unchanged. |
| `badge` (bare) / `badge--primary/success/warning/danger/info/muted/active` | `badge` + `data-variant="plain"` (bare cream pill) / `primary` (active too) / `success` / `warning` / `destructive` / `info` / `muted` | ported in bcp/surfaces: `theme/badge.css`. No attribute = the theme default (pink), so every bare badge says `plain`. Helpers (`admin_badge`, `*_BADGES` constants) now carry the variant name, not a class. |
| `alert--success/warning/danger`, `alert__title` | `data-variant="success|warning|destructive"` (no attribute = info), `data-title` on the title element | ported: `theme/alert.css`. `alert--error` had no CSS (dropped). `.error-summary` is an alert with `data-variant="destructive"` plus its own rules in the theme. `.flash` and toasts are the overlays package. |
| `card--chunky/cream/flat/sky`, `card--cream card--flat`, `card--tight`, `card__title`, `card__media` | `data-variant="chunky|cream|flat|sky|cream-flat"`, `data-size="sm"`, `card-title`, `card-media` | ported: `theme/card.css`. Staff edges are the named grounds `admin` / `dev` / `review` (applied by `.admin-page` etc. or by attribute). |
| `progress`, `progress__head/label/text/bar`, `progress--goal/boss/prize/ship/sm` | game bars: `meter`, `meter__head/label/text/bar`, `meter--goal/boss/prize/ship/sm` (custom, components.css, not Basecoat). Plain bars: `<progress class="progress" max value>` (`data-variant="admin"` for the metrics bar) | ported: `theme/progress.css`. The goal, boss, ship, free-sticker and landing bars are custom and only renamed. |
| `empty__title/text/actions` | `<div class="empty"><header><h2>..</h2><p>..</p></header><footer>..</footer></div>` | ported: `theme/empty.css`. A bare `<p class="empty">` stays (two in admin/nps): on the header/footer contract its text would turn from navy to the muted color, a visible change (open pick). |
| `table-wrap`, `table--zebra` | `table-container`, `data-variant="zebra"` | ported: `theme/table.css`. `.num` stays a cell helper. |
| `.modal` + `modal--settings/orders` | `dialog` + `data-variant="sheet"` | the legacy classes stay on the element as hooks (JS, tests, the screenshot manifest), with no CSS behind them |
| `modal--simtime` | `data-variant="sheet staff"` | orange bottom edge |
| `modal--goal` (+ `--crew`, `--boosts`, `--quests`, `--ship`) | `data-variant="goal"` (+ `crew`, `boosts`, `quests`, `ship`) | variants combine as space-separated tokens |
| `modal--guide` | `data-variant="guide"` | |
| `modal--item`, `modal--sticker` | `data-variant="item"` | see-through |
| `nps-sheet` | `data-variant="orpheus"` | |
| bare `.modal` (project modal) | `dialog` (no variant) | |
| `.review-tabs` | `.tabs` + tablist `data-variant="pill"` | |
| bare `<input>`, `<textarea>`, `<select>` (the old element defaults) | `class="input"`, `class="textarea"`, `class="select"` (a `<select>` is `select.select`) | the site look (white, 2px field border, 44px, cream inner edge) is the default of `theme/fields.css`. Two named variants exist: `data-variant="recessed"` (the landing email field) and `data-variant="inline"` (a field that reads as plain text until hovered or focused). A file, color or range input has no part and stays bare. |
| bare `<input type=checkbox/radio>` | `class="input"` (also on a `role="switch"` input) | the browser's own 24px control with the pink accent. A switch is drawn by its page rules (settings.css). |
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
The Basecoat script has nothing to attach for buttons. Onboarding pages still link the frozen whole-library CSS (onboarding_legacy.css), which
keeps leaking Basecoat's own `.btn` rules there; the theme's "put back" block is switched off on those pages (`:has(.onboarding-page)`) so their
buttons stay as they were.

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

The close button is the round ghost `.btn[data-variant=ghost].shop-sheet__close.settings-sheet__close`; its one placement stylesheet is `app/assets/stylesheets/dialog.css`.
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
nothing the site did not have. The reset is skipped on onboarding pages, whose frame keeps the frozen whole-library leak
(`onboarding_legacy.css`); the site look is what sat on top of it before. Delete that exception together with the frozen file.
Named variants (`data-variant` on the control; page rules only place them, never draw their look):

    <%# landing email field: borderless, recessed on a lavender row; size and inset edge stay with the landing page; disabled keeps the row look %>
    <input class="input lc-bar__input" data-variant="recessed" type="email" name="email" placeholder="you@example.com">
    <%# admin snapshot: a textarea or input that reads as plain text until hovered or focused; its page rules draw the border and padding %>
    <textarea class="textarea" data-variant="inline" rows="3"></textarea>
    <input class="input" data-variant="inline" type="url">

Rules that fight the base layer (paragraph margins) live in components.css, not the theme (the theme layer ranks below base).
The range script belongs to kind `slider` (`basecoat_loader.js`), so the site's custom sliders are not touched while fields is on.
File, color and range inputs and the page-specific inline editors have no Basecoat part and stay as they were.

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
