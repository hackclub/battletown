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
| `.slab-btn` | custom, never `.btn` | unchanged. |
| `progress.onboarding-top__bar` (the hairline across the top) | `progress` + `data-variant="strip"` | DONE (bcp2/entry). 4px, square, logo blue on the pale tint, fill slides 500ms. |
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

The close button is the round ghost `.btn[data-variant=ghost].shop-sheet__close.settings-sheet__close`; its one placement stylesheet is `app/assets/stylesheets/dialog.css`.
The pop-up's own frame rules in `theme/dialog.css` are unlayered and wrapped in `:where()` (zero weight): they beat the site's layered rules (`.stack > *`) like the old unlayered `.modal` did, and any unlayered site rule still beats them. Variants `settings`, `orders`, `staff`, `goal`, `boosts`, `quests`, `crew`, `ship`, `item` replace the old `.modal--*` classes in CSS; the classes stay on the elements only as hooks for JS, tests and the screenshot manifest.

## How to use tabs

A plain tab set is Basecoat's: wrapper `.tabs`, a `[role=tablist]` with `[role=tab][aria-controls]` buttons, and the `[role=tabpanel]`s as
direct children; render `aria-selected="true"` and the other panels' `hidden` on the server. basecoat.js does selection and the arrow keys.
The sliding pill (admin review) is the named variant: `<div role="tablist" data-variant="pill">`; the pill reads `aria-selected` in CSS.

    <div class="tabs" data-controller="tabs"><div role="tablist" data-variant="pill"><button role="tab" aria-selected="true" aria-controls="a">A</button><button role="tab" aria-selected="false" tabindex="-1" aria-controls="b">B</button></div><div role="tabpanel" id="a">...</div><div role="tabpanel" id="b" hidden>...</div></div>

## Toasts and the account menu (not switched on)

Toasts stay Notyf (toasts_controller.js, toasts.css): Basecoat's toaster is a bottom-anchored, collapsing, swipeable stack with its own
timers, and attaches to every `.toast`. It cannot give the top-center vertical list, the fixed 5/9/15 s timing, the no-JavaScript cards or
the form-in-a-toast. The gear menu stays a native `<details>`: it works without JavaScript, and the shot manifest and modal_controller
address its `<summary>`.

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
