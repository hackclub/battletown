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
| bare `.btn` (cream face, navy label) | `btn` + `data-variant="cream"` | The theme's default `.btn` is pink, so the cream button names itself. |
| `btn--primary` | `btn` + `data-variant="primary"` | Pink; no attribute at all also gives pink. Site markup writes it explicitly so page CSS can target it. Label stays cream (`--color-primary-contrast`), not the theme's white: open pick. |
| `btn--lg`, `btn--cta`, `btn--primary btn--lg` | `data-size="lg"` | A primary large button takes `--color-cta` (the same pink). `btn--cta` was only in the styleguide: now primary + lg. |
| `btn--sm` | `data-size="sm"` | Height stays 44px. |
| `btn--block` | `data-width="block"` | DONE (a site attribute: `display:flex; width:100%`). |
| Sign in in the onboarding top strip (a plain bold text submit) | `btn` + `data-variant="strip"` | No fill, no edge, 44px tap height, hover link color + underline, navy focus ring, no press nudge, no fade (`transition: all 0s`), the browser's own tap flash. `<%= button_to "Sign in", path, class: "btn", data: { variant: "strip" } %>` |
| `btn` wrapping label | `data-wrap="text"` | DONE (a site attribute: the label wraps and centers, `max-inline-size: 100%`; the YSWS "Nevermind" button). |
| `btn--danger` | `data-variant="destructive"` | Label cream, as before. |
| `btn--ghost` | `data-variant="ghost"` | Hover: cream fill + underline, as before (not the Basecoat blue tint). |
| `btn--icon` | none | dead modifier, dropped. |
| the toast's dismiss cross | `btn` + `data-variant="bare"` | no fill, no edge, takes the ink it sits on; used only inside a toast |
| the round pop-up close button (`.shop-sheet__close` and every hand-built cross) | `shared/_dialog_close`: `btn` + `data-variant="close"` | one partial renders it for every pop-up; `dialog.css` only places it |
| `.btn--text`-like survey links, the ship prompt's "Not now" | `data-variant="text"` (bold, link color) / `data-variant="underline"` (navy, thickens on hover) | two different looks, two names |
| `.modal`, `.modal--settings/orders/guide/quests/...` | `dialog` + `data-variant` (`sheet`, `sheet staff`, `goal`, `goal crew`, `goal ship`, `guide`, `item`, `orpheus`); none for a plain project card | the `modal` and most `modal--*` hook classes are gone. `modal--settings`, `modal--orders`, `modal--guide`, `modal--quests` and `nps-sheet` stay on the element only because the screenshot manifest, `shoot.py` and many tests select them; no CSS has a rule for them |
| `.slab-btn` | custom, never `.btn` | unchanged. |
| `progress.onboarding-top__bar` (the hairline across the top) | `progress` + `data-variant="strip"` | 4px, square, logo blue on the pale tint, fill slides 500ms. |
| `badge` (bare) / `badge--primary/success/warning/danger/info/muted/active` | `badge` + `data-variant="plain"` (bare cream pill) / `primary` (active too) / `success` / `warning` / `destructive` / `info` / `muted` | ported in the surfaces port: `theme/badge.css`. No attribute = the theme default (pink), so every bare badge says `plain`. Helpers (`admin_badge`, `*_BADGES` constants) now carry the variant name, not a class. |
| `alert--success/warning/danger`, `alert__title` | `data-variant="success|warning|destructive"` (no attribute = info), `data-title` on the title element | ported: `theme/alert.css`. `alert--error` had no CSS (dropped). `.error-summary` is an alert with `data-variant="destructive"` plus its own rules in the theme. `.flash` and toasts are the overlays package. |
| `card--chunky/cream/flat/sky`, `card--tight`, `card__title`, `card__media` | `data-variant="chunky|cream|flat|sky"`, `data-size="sm"`, `card-title`, `card-media` | ported: `theme/card.css`. Staff edges are the named grounds `admin` / `dev` / `review` (applied by `.admin-page` etc. or by attribute). |
| `progress`, `progress__head/label/text/bar`, `progress--goal/boss/prize/ship/sm` | game bars: `meter`, `meter__head/label/text/bar`, `meter--goal/boss/prize/ship/sm` (custom, components.css, not Basecoat). Plain bars: `<progress class="progress" max value>` (`data-variant="admin"` for the metrics bar) | ported: `theme/progress.css`. The goal, boss, ship, free-sticker and landing bars are custom and only renamed. |
| `empty__title/text/actions` | `<div class="empty"><header><h2>..</h2><p>..</p></header><footer>..</footer></div>` | ported: `theme/empty.css`. A bare `<p class="empty">` stays (two in admin/nps); a one-line message on a staff page is `<p class="empty" data-variant="line">` (see Admin variants): on the header/footer contract its text would turn from navy to the muted color, a visible change (open pick). |
| `table-wrap`, `table--zebra` | `table-container`, `data-variant="zebra"` | ported: `theme/table.css`. `.num` stays a cell helper. |
| `admin-table--cards` (phone: one card per row) | `table` + `data-variant="zebra cards"` (tokens combine; the old class `admin-table--cards` is gone) | `theme/table.css`, with the admin cell helpers (`.admin-table*`). |
| `.admin-pager__off` (disabled pager end) | `btn` `data-variant="off"` + `aria-disabled="true"` | `theme/button.css`. |
| boss tabs, analytics report links, NPS view row | one `nav.admin-filters` row (no `admin-filter` hook classes any more) of `btn` pills, `data-variant="cream"`, current `primary` + `aria-current` | links to other URLs are navigation, not scripted tabs. |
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

Context rules on a quiet button (components.css, next to the bands): a ghost button on a dark band (`.band--map`, `.band--ink`) or on the dark stage (`.on-map`) takes the cream label (`--btn-fg`) and keeps a clear hover fill; inside a light sheet (`.on-light`, the pop-up dialogs) it goes back to the navy label; and only the Settings and orders dialogs add a cream hover fill (`dialog[data-variant~="settings"]`, `dialog[data-variant~="orders"]`). These are the `--btn-*` recolor mechanism above applied by the ground the button stands on, so they are context rules, not named variants (a named variant would have to be repeated on every quiet button in those places).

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

The close button is the button part's named variant `data-variant="close"`, always rendered by `shared/_dialog_close` (default class `shop-sheet__close`; pass `data:` for a Stimulus target). Its look is the button theme; `dialog.css` only places it in each header.
The pop-up's own frame rules in `theme/dialog.css` are unlayered and wrapped in `:where()` (zero weight): they beat the site's layered rules (`.stack > *`) like the old unlayered `.modal` did, and any unlayered site rule still beats them. Variants `settings`, `orders`, `staff`, `goal`, `boosts`, `quests`, `crew`, `ship`, `item` replace the old `.modal--*` classes in CSS; the classes stay on the elements only as hooks for JS, tests and the screenshot manifest.

## How to use tabs

A plain tab set is Basecoat's: wrapper `.tabs`, a `[role=tablist]` with `[role=tab][aria-controls]` buttons, and the `[role=tabpanel]`s as
direct children; render `aria-selected="true"` and the other panels' `hidden` on the server. basecoat.js does selection and the arrow keys.
The sliding pill (admin review) is the named variant: `<div role="tablist" data-variant="pill">`; the pill reads `aria-selected` in CSS.

    <div class="tabs" data-controller="tabs"><div role="tablist" data-variant="pill"><button role="tab" aria-selected="true" aria-controls="a">A</button><button role="tab" aria-selected="false" tabindex="-1" aria-controls="b">B</button></div><div role="tabpanel" id="a">...</div><div role="tabpanel" id="b" hidden>...</div></div>

## How to use toast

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
Notyf is gone (importmap, vendor). The wrapper of a button after the sentence is `.toast__action`; the white button inside a live toast is scoped to `.toasts[data-ready]` (the no-JavaScript card keeps the plain pink button, as before). Nothing clears the list before Turbo caches a page, so a toast still showing when you leave comes back on Back, as the Notyf one did.

## Variants by kind

One table per kind. Every row is read from the theme partial `theme/<kind>.css`, which is the only place a look is drawn; page stylesheets only place parts (margin, grid area, width). Live examples of every variant are on `/dev/styleguide`. Tokens in one `data-variant` combine with a space. A new look is a new row here and a new variant there, never a page override. Same name, same look: when two areas needed a look with one name, the one rule serves both (`close`, `strip`). Different looks have different names (`text` and `underline`; `round` and `arrow`).

### Button (`btn`)

| Attribute | Value | What it is |
| --- | --- | --- |
| `data-variant` | `primary` | pink, the main action (no attribute gives the same pink). Label cream (open pick: white) |
| `data-variant` | `cream` | the plain button: cream face, navy label (the old bare `.btn`) |
| `data-variant` | `ghost` | quiet: no fill, hover gives a cream fill and an underline |
| `data-variant` | `destructive` | red, danger actions |
| `data-variant` | `secondary / blue / outline / link` | Basecoat extras the theme keeps themed; the site rarely uses them |
| `data-variant` | `bare` | no fill, no edge, takes the ink it sits on; used inside a toast (the dismiss cross) |
| `data-variant` | `close` | the round close button of every pop-up (cream face, navy cross, full radius). Rendered only by `shared/_dialog_close`; placement is `dialog.css` |
| `data-variant` | `strip` | the plain bold "Sign in" text in the onboarding top strip: no fill, no edge, no fade |
| `data-variant` | `off` | a disabled pager end (use with `aria-disabled="true"`) |
| `data-variant` | `send, send-caret` | the review bar's verdict button and its caret (one split button) |
| `data-variant` | `outcome` | one row of the verdict menu (`data-outcome` picks the color; disabled is struck through) |
| `data-variant` | `back` | the square corner button on the review page (page only places it) |
| `data-variant` | `arrow` | the round scroll arrows of the review queue strip (2.25rem, hard shadow) |
| `data-variant` | `round` | the white round back link of the ship form (3.25rem, hard 3px edge) |
| `data-variant` | `scrim` | a dark disc with a white cross over a screenshot (remove) |
| `data-variant` | `quiet-icon` | a bare muted icon button (the to-do remove cross) |
| `data-variant` | `icon-link` | a 22px icon link in the ship snapshot; token `empty` is dashed and dim |
| `data-variant` | `panel, panel-danger` | the dev event simulator's buttons on its dark panel |
| `data-variant` | `staff-chip` | the footer's Dev login inside its staff chip: takes the chip's tint and ink |
| `data-variant` | `toc` | a pill link in the style guide's table of contents |
| `data-variant` | `row, pill` | the next-step button of the dashboard band: a slim full-width row, or the same as a content-wide pill in the display type |
| `data-variant` | `text` | an underlined bold link-style button in the link color (the survey's Change and Not now); with `data-size="sm"` a 36px strip |
| `data-variant` | `underline` | a quiet underlined navy text button in the body type; the underline thickens on hover ("Not now" in the ship prompt) |
| `data-variant` | `tint` | the round icon-only back arrow of the Armoury and the sticker claim page |
| `data-variant` | `copy` | the pink Copy button inside the team pop-up's link field |
| `data-variant` | `plate` | the free-sticker claim link of the dashboard corner (the stage plate shape) |
| `data-variant` | `scene` | the quiet button on a painted band ("All projects"); `.btn__count` inside it draws the count |
| `data-variant` | `overlay` | a see-through button laid over a picture (the docs recording's pause toggle); no fill, edge or hover change, the page places it and draws its paused mark |
| `data-variant` | `raised` | a peach face inside the cream edge (ship form helper buttons) |
| `data-variant` | `bordered` | a white face with the 2px field border (the screenshot picker's Change) |
| `data-variant` | `upload` | the pink call to action inside the screenshot drop zone (the click goes to the label around it) |
| `data-variant` | `submit` | the big pink Submit of the ship form |
| `data-variant` | `chip-close, tile-bin` | the small round cross inside a quest chip; the round navy bin on a filled screenshot tile |
| `data-size` | `sm / lg / choice / icon` | `sm` and `lg` size the button (44px minimum tap target holds); `choice` is the 96px two-way question button; `icon` is square icon padding |
| `data-width` | `block / wide / nowrap / wrap` | full width; 8rem minimum (Yes / No); never wraps; a long label wraps inside its row |
| `data-wrap` | `text` | a long label wraps and centers (`data-wrap="text"`: the YSWS "Nevermind" button) |

### Badge

| Attribute | Value | What it is |
| --- | --- | --- |
| `data-variant` | `plain, info, success, destructive, warning, muted, primary` | the status pills (no attribute is the plain cream pill) |
| `data-size` | `sm / lg` | `sm`: a small status badge set in a title; `lg`: the "Saved" status line |
| `data-variant` | `streak` | the yellow, tilted streak multiplier chip |
| `data-variant` | `today, today-cell, due, missed, date` | week strip, calendar and ship bar pills (the page places them) |
| `data-variant` | `tier-easy, tier-medium, tier-hard` | the quest difficulty pill, always words |
| `data-variant` | `scrim` | a dark see-through pill over a screenshot ("Primary") |
| `data-variant` | `chip-blue, chip-pink, chip-yellow` | the colored word in a landing step title |
| `data-variant` | `sale, sale-tiered` | the white sale tag on a prize |
| `data-variant` | `name` | a Hackatime project name: outlined, mono, wraps |
| `data-variant` | `count, bonus, coins, chip` | the ship form pills: "3 to do" (`data-zero="1"` turns it green), "+10%", "about 40 coins", the quest chip |
| `data-variant` | `score, disc` | the survey's "Your score" chip and the round number disc inside it |
| `data-variant` | `verify` | the one-line "Coins locked until you verify" pill with a link and an info mark |

### Alert

| Attribute | Value | What it is |
| --- | --- | --- |
| `data-variant` | `success, warning, destructive` | status colors (no attribute is the info look); `data-title` marks the title |
| `data-variant` | `callout` | info look with a roomier box and the large corner ("Is this yours?") |
| `data-variant` | `note` | the warning look for a quiet note with a title ("coins unlock when you verify") |
| `data-variant` | `inherit` | the info look with the surrounding text color (the profile note) |
| `data-variant` | `destructive-outline` | red message with a 2px line all round (the survey's "write something first") |
| `data-variant` | `boxed` | combine as `destructive boxed`: a stand-alone box with a 2px edge on every side |
| `data-variant` | `referral` | "Welcome from X!" banner on the landing hero |

### Card

| Attribute | Value | What it is |
| --- | --- | --- |
| `data-variant` | `chunky, cream, flat, sky, admin, dev, review` | the base card looks and the staff edges (named grounds) |
| `data-size` | `sm / list / rows` | `sm` tight padding; `list`: a card of rows (sets `--radius`, `--pad`); `rows`: hairline rows with small block padding |
| `data-variant` | `mini / pane` | a white mini card inside another box; a pale-blue open-row panel inside a card |
| `data-variant` | `sheet` | the ship form's white sheet (with `data-size="sm"` the "What's left" card) |
| `data-variant` | `ring-danger, ring-warning` | a ship page card in a 3px ring (rejected, changes needed) |
| `data-variant` | `stat` | a small outlined number tile (the profile) |
| `data-variant` | `panel, panel-white` | the large cream or white sheet for a page section or form |
| `data-variant` | `plate` | a translucent cream sheet over a painted scene (feedback; keeps the soft shadow, open pick) |
| `data-variant` | `landing, landing-step, landing-media` | white cards on the landing sky with a lavender hard edge |
| `data-variant` | `tile, tile-sm, tile-chart` | the cream tiles of the dashboard stage (ship rewards, prize, pace chart) |
| `data-variant` | `note` | a cream box with a 2px line, no lift (reviewer to-dos) |
| `data-variant` | `box + tokens cream, plain, thin, cream-edge, wide, tile, hot, alert, score, ink` | the flat 2px-edged staff box (tokens combine with a space); `ink` keeps the ground's brown text |
| `data-variant` | `quest-day` | a day on the admin quest calendar (no shadow) |
| `data-variant` | `admin-stat` | a staff stat tile (bold small term, big figure) |
| `data-variant` | `queue (+ current), ship` | review queue tile, ship list row |

### Progress (a native `<progress>`)

| Attribute | Value | What it is |
| --- | --- | --- |
| `data-variant` | `admin` | the staff bar |
| `data-variant` | `slim` | 12px pink bar in the calendar prize tile |
| `data-variant` | `plate` | the free-sticker bar inside the blue plate (a full pill; radius from `--chip-radius`, `--chip-pad`) |
| `data-variant` | `strip` | the hairline across the top of the sign-up funnel |
| `data-variant` | `prize` | the Armoury pop-up price bar (turns green once affordable) |

### Empty state

| Attribute | Value | What it is |
| --- | --- | --- |
| `data-variant` | `plain` | words on the scene with no box ("A boss is on its way.") |
| `data-variant` | `line` | a one-line "nothing here yet" message on a staff page (the old info-alert look) |

### Table

| Attribute | Value | What it is |
| --- | --- | --- |
| `data-variant` | `zebra, cards` | striped rows; `cards` turns each row into a card on a phone (tokens combine) |
| `data-variant` | `divider` | a section row inside a table body (`<tr data-variant="divider">`) |
| `data-variant` | `sheet` | a table inside the docs' white reading sheet: a 2px cream edge all round, no shadow, cream headings in body type, wrapping cells (put it on the `table-container` and on the `table`) |

### Dialog

| Attribute | Value | What it is |
| --- | --- | --- |
| `data-variant` | `sheet` | Settings and orders (full-screen sheet on a phone); token `staff` gives the orange edge; `settings` / `orders` tune the two |
| `data-variant` | `goal` | top-hanging sheet: daily goal, team (`goal crew`), boosts, quests, ship (`goal ship`) |
| `data-variant` | `guide` | the wide one-question pop-up |
| `data-variant` | `item` | the see-through item and sticker pop-up |
| `data-variant` | `orpheus` | the survey sheet |

### Accordion

| Attribute | Value | What it is |
| --- | --- | --- |
| `data-variant` | `faq` | the landing FAQ |
| `data-variant` | `boxed / plain (+ quiet, spaced, bold, tap, readme)` | staff disclosures: stuck groups, cohorts, option groups, the review README box |

### Tabs

| Attribute | Value | What it is |
| --- | --- | --- |
| `data-variant` | `pill` | the sliding pill of the review page (`<div role="tablist" data-variant="pill">`) |
| `data-variant` | `line` | the underlined tab row |

### Toast

| Attribute | Value | What it is |
| --- | --- | --- |
| `data-` | `toast-static` | a toast that must never be timed (styleguide samples, the "Now on" notice); `data-category` notice, error, warning, else pale |

### Fields (input, textarea, select, checkbox, radio, label)

| Attribute | Value | What it is |
| --- | --- | --- |
| `data-variant` | `recessed` | the landing email field: borderless, recessed |
| `data-variant` | `inline` | a snapshot field that reads as text until hovered or focused |
| `data-variant` | `compact` | a 20px checkbox or radio (pace rows, to-do ticks); on a textarea, 5rem minimum height |
| `data-variant` | `row, mono, code` | a to-do row textarea; monospace areas (names, pasted JSON) |
| `data-variant` | `dropdown` | `summary.input`: the closed face of a native `<details>` dropdown (the Hackatime picker) |
| `data-variant` | `option, option-card` | a control inside a tappable option row; the label row (option-card is the dashboard's inline list) |
| `data-variant` | `choice` | `.option` (components.css): a bordered row of a group of a few options, pink edge and surface fill when picked (the Armoury and order colors and sizes). Not the same as `question` |
| `data-variant` | `question` | `label.option`: an answer as a boxed row, navy edge when picked (the tutorial question) |
| `data-variant` | `panel` | the dev event simulator's number, checkbox and radio controls |
| role | `switch` | `input.input[type=checkbox][role=switch]`: the Settings switch |

### Option rows and picture cards

| Attribute | Value | What it is |
| --- | --- | --- |
| `data-variant` | `more` | `details[data-variant="more"]`: a bold underlined "See all prizes" link that goes once open |
| class | `option-setting, option-score` | one Settings row (a switch and its words); one number of the feedback 1-10 question |

### Fields: how to use

Usage: `<div class="field"><label class="label" for="x">Name</label><input id="x" class="input"><p class="field__hint">...</p></div>`;
`<textarea class="textarea">`; `<select class="select">`; `<label class="label option"><input class="input" type="checkbox"> Text</label>`.
Rails helpers take the class: `f.text_field :a, class: "input"`, `f.label :a, class: "label"`, `check_box_tag ..., class: "input"`.
The theme (`theme/fields.css`) has three blocks (plus the two named variants below, which are not a block of their own): (1) the site look, on every page; (2) the neutral look of

the `/dev/basecoat` showcase (`body.basecoat-ground`); (3) a reset (`all: revert`) of Basecoat's own structure on site pages, so a part adds
nothing the site did not have. The onboarding ground (block 4, `.onboarding-page`) sits on top of the reset and gives the funnel's fields what they have always had.

Rules that fight the base layer (paragraph margins) live in components.css, not the theme (the theme layer ranks below base).
The range script belongs to kind `slider` (`basecoat_loader.js`), so the site's custom sliders are not touched while fields is on.
File, color and range inputs and the page-specific inline editors have no Basecoat part and stay as they were.

## Named grounds

A ground is a context that retunes the parts inside it without a page override. Each lives in a theme partial.

- `.onboarding-page` (sign-up funnel, YSWS import pages), table below.
- Staff ground (`.admin-only`, staff.css): the orange-edged frame every staff-only box shares; the review page field ground (`.review-page`, theme/fields.css).
- Prize card (`.shop-item`, theme/button.css): a `.btn` inside keeps a pink edge when primary and stays readable when disabled. Badge status marks `.badge.shop-status--<status>` (theme/badge.css).
- Pale ground (`.ov-list`, `.edit`): a cream or secondary button takes the pale-blue face; "open row" steps it back while a row is open (theme/button.css).
- Sheet title band (`.settings-sheet__head`, `.nps-sheet__head`): the blue paper-cut band with the royal edge, one rule in dialog.css.
- `/dev/basecoat` (`body.basecoat-ground`): keeps Basecoat's own look; the site themes skip it.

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

## Custom parts that stay, with the reason

Everything below was weighed against a Basecoat part and kept. Pixels and code are untouched. One line each: what it is, and why no part fits.

### Menus, toasts and notices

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

### Onboarding
- Hold-to-sign slab `.slab-btn` (pledge): the owner's one raised button, no Basecoat button lifts over a fixed base.
- Pledge block (`.pledge*`): a ceremony, not a form.
- World art and scene (sky, hills, trail stones, boss and prize pictures, confetti): art.
- Slider (`.slider*`, `onboarding_world.css`; the dashboard goal slider shares it, so a move would need identical pixels on both and is left as is): Basecoat's slider is not the site's stepped, labeled one.
- Option rows and picture cards (`theme/option-rows.css`): a Battletown part with no Basecoat equivalent.
- Transitions between steps (`onboarding_transition_controller.js`, `.transition*`): animation, not a part.
- Info illustrations (`.info__*`): art.
- Prize dock and top strip layout (`.onboarding-dock`, `.onboarding-top`): fixed placement.

### Docs (`pages/docs`, added to main 2026-12-16)
The docs pages are built from the parts above: the way back is `shared/_back_button` (the button variant `tint`), the white sheet is `card` `panel-white`, the previous page is the button variant `outline` (white) and the next page `primary`, the table is `table-container` and `table` with variant `sheet`, the recording's pause toggle is the button variant `overlay`. Custom parts that stay: the contents list `.docs__contents` (a `<details>` bar that folds out the page list and sticks beside the sheet, with a progress track drawn along its section links by `docs_nav_controller.js`: Basecoat's accordion is a stack of titled sections, not a navigation list), the numbered steps and tick lists `.docs__steps` and `.docs__checks` (drawn numbers and ticks on plain `ol` and `ul`), and the picture frames `.docs__figure` (a tinted frame around a screenshot or recording).

### Landing
- Raised slab call to action `.slab-btn.cta` (hero, dock, sign-in): the owner's one raised button; no Basecoat button lifts a face over a fixed base.
- Count tab `.lc-pill` under the button: a shape butted to the button, not a status badge.
- Dock `.lc-dock` (fixed navy bar, slides in and out by `landing_dock_controller.js`): no toast, dialog or card fits a fixed action bar.
- Sale banner `.lc-salehead`: a rotated pink promo sticker, not a message.
- Painted hero, boss, prize stickers (die-cut SVG filter), hand-drawn scribble arrows, sticker fan, event photos, footer hills and flag, the tagline outline text, the style 3 scribble on a sale tag: art.
- Count in the call to action `.cta__count`: a blue number pill inside the slab button's label (its own inset shadow, sized in em with the button's text); it is part of the custom slab CTA, not a status badge.
- Content type inside the landing cards (`.lc-step__title`, `.lc-step__body`, `.lc-step__n`, and in the preview-only example card `.lcl-proj__shot`, `figcaption`, `b`, `span`): the fonts, sizes and colors of the copy and the picture rounding stay in the landing stylesheet. The card chrome (fill, radius, edge, padding) lives in the `landing`, `landing-step` and `landing-media` variants.
- Footer links, `.lc-hero__more` (preview only), `.lcl-label` and `.lcl-sale` (preview only): plain links and decoration, no button look is drawn.

### Shop
Custom parts that stay (no Basecoat part fits): the Armoury shelf tile and price tag plate (`.shelf*`, `.item-tag*`, painted game art with clip-paths); the sale banner (painted sign); the item pop-up stage, glow and photo (`.item-sheet*`) and the sticker art (`.sticker-art*`); the hold-to-redeem slab (`.redeem*`, a charge-up mechanic with shake and burst); the merch day dots (`.merch-day*`, a 7-state glyph display); Plinko (canvas) and its leaderboard list (`.plinko__list`, a counter-numbered list with a highlighted row); the prize price pill (`.shop-item__price`, shared with dashboard pieces); the order and merch definition-list rows (`.shop-sums`, `.shop-timeline`); the address preview (`.address-preview`, a dashed-outline "this is where it will go" box: a card has a solid cream edge and a shadow, an alert has a status mark, neither is a dashed preview, and the look is used in one place); plain tiles that are placement only, not parts: `.shop-order__art` and `.merch-item__emoji` (a round tinted emoji holder, 3.5rem and 3rem; an avatar part would add an image contract these emoji do not have), `.shop-item__art` (a white rounded photo ground), `.shop-lock` (a width-limited grid for the locked-shop message); the "Check again" and "Try again" plain links (`.address-step__again`, bare `link_to`) stay as links until the owner picks one of four button looks (open pick in changes/shop.md).
Cancel order keeps the native `confirm()` (owner ruling pending).

### Settings, profile, feedback, NPS
Custom parts that stay (no Basecoat part fits): Orpheus mascot, speech bubble, confetti canvas and the sheet head art (painted game art); the NPS score boxes (`.nps-scale__box`, raised press physics); the option parts `option-setting` and `option-score` (Battletown's own, in theme/option-rows.css next to the onboarding option rows and picture cards: Basecoat has no option row or radio card; they differ from the shop choice rows in radius and padding, an open pick); the profile ship list and empty lines (`.profile__ships`, `.profile__empty`, placement of plain lines, not an empty state); the avatar (`.avatar`: a generated initial or Slack picture in a 12-color palette, 2.5rem and 5rem, used by the dashboard's stage fighters and the team picture too; Basecoat's avatar is an image or fallback span at 24, 32 and 40px with its own group and badge slots, so neither its sizes nor its markup fit, and the kind stays held back); the Orpheus skip button placement (`.nps-bubble__skip`, a button inside the painted bubble) and the sheet titles (`.settings-sheet__title`, `.nps-sheet__title`, heading type for the title band, which is itself a dialog.css look rule on the blue gradient); flame, prize and sticker art.

### Dashboard stage

- Scene and boss: the arena, fighters (and their hover card `.stage__tip`, built in ERB and in `boss_fighters_controller.js`), the boss HP bar and its preview tip, plates: game art.
- Goal bar (v1) with ticks and marks, ship bar (v2) with its marks, `due`/`missed` pills and the "now" marker: chart annotations positioned by `goal-mark`; the stripes and rim are the bar's look.
- Goal slider (`.slider`, native range under a custom track and thumb): Basecoat has no slider part for this look.
- The raised slab Ship button `.slab-btn.ship-cta`: house-ruled custom (RULINGS rule 3).
- Streak chip, gear and quests opener skins, week day tiles, prize cell, calendar day cells, sticker plates: the game's cream tile and corner family (a button or card part would lose the tilt, lift and states). Open pick: one tile variant would need the lifts and radii unified (not pre-approved).
- The quests count (`.stage__quests-count`, a green number on the corner of the quest opener): part of the quest button, which is custom by ruling; its look lives in quests.css with the button.
- The calendar panel: a non-modal `section[role=dialog]` (open pick: do not make it modal); its shadow is now hard.
- The held-coins tag (`.held-coins`, shared/_held_coins, coin-hold flag): a `badge` with `data-variant="muted"`. The page rules in components.css only place it (hang it under the coin plate, shorten the words) and set its text color on the map; the look is the badge's.
- The coin tag (`.stage__coins`, dashboard_v2.css): the painted coin tag shared with the Armoury (a painted image with a number on it, not a badge).
- The calendar grid (`table.cal-grid`, dashboard_v2.css): a month grid of tappable day cells with tilt and states; Basecoat's table part is rows of text data, so it would lose the cell look (inventory TB1: custom keep).
- The invite slot "+" (`.stage__slot`, dashboard.css): a dashed empty-seat tile in the team strip, drawn like the seats around it; not a button look.
- The dev strip (`details.stage__dev` and its summary, dashboard.css): a dev-only native disclosure with its own strip look; it is not shown to players.
- The "Edit project" link (`.stage__edit`, dashboard.css): a small text link set into the stage scene beside the project name, not a button.
- The fighter hover card `.stage__tip` and the boss-bar tip: Basecoat's tooltip is text only.

### Dashboard pop-ups, quests, team, tour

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

### Admin
Kept as they are, no Basecoat part fits: the chart drawing and the funnel river (`.admin-chart*` content, `.admin-split*`, `.admin-river*`; SVG drawn by `admin_chart_helper`; their box is the card variant `box`), the Slack message preview (`.slack-*`, must look like Slack), the dashboard stat strip (`.admin-stats`, a row of figures with a left rule), boss art thumbnails and the boss picker preview strip.
The nav "More" `<details>` (layouts/_admin_nav) stays native: it is a disclosure of navigation links that works without JavaScript and keeps Turbo's cache state; Basecoat's dropdown-menu is a scripted action menu (`role="menu"`, `menuitem`) that would mislabel page links and need JS (same reason as the gear menu).
The lazy dashboard sections keep their "Loading..." text link (no-JavaScript fallback that is replaced in a moment); a skeleton would change what is shown (open pick).
Also kept custom in admin: the dashboard boss `<meter class="admin-boss__meter">` (a native meter, the boss HP bar is game art), the two bare file inputs (boss_images/index, quests/_form: a native file picker has no Basecoat part), the nav pills and panel `.admin-nav__link` and `.admin-nav__menu` (admin_dashboard.css: navigation links in a native disclosure, see above), `.admin-notes__item` (a quoted note with a left rule, not a card or an item) and `.admin-flagged-chip` (a bold line with a link, not a badge).

### Admin review and dev pages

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
- Quest note (`.snapshot-quest__note`, ships/_snapshot and _checklist): a quoted player note with a left rule and a tint; not an alert (no edge, no icon) and not a card, the same kind as `.admin-notes__item`.
- Reviewer avatar ring (`.review-queue__holder .avatar`, `.ship-card__holder .avatar`): sizes the shared avatar for a queue tile or a list row; a placement and size of the shared part, kept in the page because the two sizes are used nowhere else.
- `.admin-dl` (ships/show, the tutorial guard): a key/value grid next to `.dl.dl--key-10`. It differs in two places (it aligns rows on the text baseline and does not collapse to one column on a phone), so merging would move pixels (open pick, see the changelog).
- Event simulator shell, `.slab-btn`, `.sg-*` style guide furniture, `/dev/basecoat` (keeps Basecoat's own look).

### Projects

- Hackatime multi-select (`multi_select_controller.js`, `details.multi__box`): a native `<details>` that works open with no JavaScript, with a search box, a live count in its summary,
  Escape that closes only the dropdown (the surrounding dialog stays open) and a "nudge" on the disabled reason. Basecoat's combobox/popover would change the no-JS fallback and the keys.
- Project switcher menu on the dashboard band (`project_switch_controller.js`, `account-menu`): a painted-scene pill that opens upward and flips by room; ported together with the account menu later.
- Edit-page folds (`.edit-summary`, drawn chevron) and `.ov-name` link with its chevron: placement and the chevron glyph only; the summary look is the shared disclosure one.
- `.multi__more-toggle` (the "Show fewer" bare `<button>` at the foot of the Hackatime list): the twin of the `details` summary "Show all N" (`.multi__more`), drawn with the shared disclosure look (`disclosure__summary`, `data-variant="more"`); part of the custom multi-select above.
- Hackatime dropdown panel (`.multi__panel`, `.multi__options` scroll box): a bordered box that opens under the dropdown's face; part of the custom multi-select above, no Basecoat popover (it would change the no-JavaScript open list and the keys).
- `.project-pic` (the project picture tile and its `--sm`/`--md` sizes): an image tile with a fixed width, not a Basecoat avatar (it holds a ship screenshot or a drawn placeholder, square-cornered).
- `.edit-row__saved` ("Saved" line that fades out): a status line with its own fade, not an alert; it wears the shared `settings-saved` look.
- `.ov-row` / `.ov-pick` (`projects_overview.css`): a list row with a radio cell, a picked-row fill (`:has(.ov-radio:checked)`, cool ground), a hover fill on the radio cell only and a 120ms fill fade.
  It is a choice row, not a Basecoat `item` (an item has no selected or hover-on-one-cell state, and the whole left cell is the radio's label while the name stays a separate link). The look lives only in these rules, so a second use would be a new named variant of the list card's rows.
- `.edit-row` dividers (`projects_edit.css`): one hairline of `--color-cream-edge` between the rows of the `data-size="rows"` card, dropped on both sides of an open row so its pale panel sits flush. A divider that depends on which neighbor is open is state of this row list, not a card or table look.
- `.project-switch__button` trigger and `.project-switch__item` / `__rule` (`project_entry.css`): the tint, hover/open tint, focus ring and item hover belong to the painted-scene switcher above and move with the account menu port, not before.
- `.dialog .projects-actions` (`projects.css`): the dialog's button row takes the dialog ground and sticks to its bottom edge only on roomy windows; a placement and stacking rule of this form's footer, not a dialog look.
- `.multi__reason--nudge` (`projects.css`): the 3px ring that flashes on a disabled-reason line when its disabled button is pressed; script-driven attention state of the custom multi-select, not an alert.
- `modal_controller.js` and the `data-controller="modal"` projects dialog: the discard `confirm()`, backdrop and frame behavior are kept (behavior, not a look).

### Ships and the ship form

- `.ship-shot__replace` (the "Replace" overlay of a filled screenshot tile, a bare `<button>` laid over the whole tile): part of the screenshot tile below; it has no fill or edge of its own, so no button variant applies.
- Screenshot tiles (`.ship-shot*`, `ship_shot_controller.js`): a dashed "Add screenshot" label tile with a hidden file input, and a filled tile with a Replace overlay (whole-tile hit area) and a bin (button variant `tile-bin`) that appear on hover, focus or first tap. Basecoat has no dropzone or image tile.
- Screenshot picker (`.shot-picker*`, `shot_picker_controller.js`): a styled drop zone over the real file input (native control without JavaScript), drag and drop, preview, type and size messages.
- Ship thumbnails (`.ship-images__thumb`, `.ship-shots__*`): a cropped 4:3 picture and its link; shared with the project picture. Not an avatar (fixed aspect crop, square corners).
- Sections (`.ship-item`, `.ship-sheet__open/__done`, `ship_form_controller.js`): the form's own Not done / Done state machine with a row grid; the tick (`.ship-item__tick`), "What's left" list with its ring and fold-away (`.ship-left`, `.ship-ring`), check lines with their spinner (`.ship-checks`). Game-like state animations, not an accordion or item.
- Phone bar (`.ship-phone-bar`): a fixed bottom bar; its children are the badge and button variants above.
- Add quest menu (`details.ship-addquest`, `.ship-add`, `.ship-addquest__menu`): a native `<details>` that works without JavaScript and opens in the flow (the sheet clips overflow, so a floating Basecoat dropdown-menu would be cut off). It closes on an outside click only; Escape and arrow keys are not added (open pick).
- Details list (`dl.ship-dl`): a two-column key-value layout; Basecoat has no description list.
- Reviewer to-do quote (`.reviewer-notes__quote`): a left-bordered quote block.

Dead code deleted after grep proved it unreferenced (kept for the record): `.ship-details*`, `.ship-actions`, `.ship-rate`, the five-slot `.ship-images*` rules (only `.ship-images__thumb` is live), `_quest_picker.html.erb` and `.quest-picker__list/item/text/note/desc`, the helper `ship_details_summary`. The classes `ship-pill`, `ship-bonus`, `ship-chip`, `ship-coins`, `ship-submit`, `ship-note`, `ship-result--*` stay on elements only as hooks for tests and the controller.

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

## Layer note for cards, badges, alerts, tables, progress and empty states

Their themes are written in the site's own `components` layer (where the legacy rules were), so they rank against the site's p, h, a and `.dl` rules as before. `app/assets/tailwind/application.css` is linked first, so its `@layer` line now also declares the site's layer names (`reset, base, layout, components, utilities`) in the order the stylesheets build gives them; without that, `components` would be created below `base`. The button branch adds its own layer name to the same line: merge the two by keeping the order `layout, battletown-button, components`. Structure-file leaks that the legacy rules never had are put back with zero-specificity `revert` rules (not on onboarding pages, whose frozen whole-library CSS keeps its leak); note that Tailwind's `border-b` also sets a border style, so a width `revert` alone leaves a solid border.

## /dev/basecoat keeps Basecoat's own look for these kinds

The six site themes (card, badge, alert, table, progress, empty) are scoped with `:where(.basecoat:not(.basecoat-ground))`, so they skip the standalone showcase. `showcase.css` imports `showcase/<kind>.css` after each kind: Basecoat's Vega slice plus the showcase's own baseline theme. The page looks as it did before the port.


