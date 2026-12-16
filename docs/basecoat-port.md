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
| bare `.btn` (cream face, navy label) | `btn` + a NEW named variant, e.g. `data-variant="cream"` | The theme's default `.btn` is PINK, so bare Basecoat `.btn` is NOT the legacy bare button. |
| `btn--primary` | `btn` (no variant) | pink fill. The legacy label is cream (`--color-primary-contrast`), the theme's is white: unify only as a logged drift. |
| `btn--lg`, `btn--cta`, `btn--primary btn--lg` | `data-size="lg"` | CTA pink is `--color-cta`; check the size and radius against `--btn-min-h`, `--radius-lg`. |
| `btn--sm` | `data-size="sm"` | min-height stays 44px. |
| `btn--block` | utility `w-full` (add the view to `@source`) or a named size | |
| `btn--danger` | `data-variant="destructive"` | |
| `btn--ghost` | `data-variant="ghost"` | hover and underline differ: match in the partial. |
| `btn--icon` | none (dead modifier, no CSS) | |
| `.slab-btn` | named variant, never `.btn` | custom, kept as is. |
| `badge--primary/success/warning/danger/info/muted/active` | `data-variant` of the same meaning, added to `theme/badge.css` | Basecoat's own: primary, secondary, destructive, outline. |
| `alert--success/warning/danger` | `data-variant` named variants in `theme/alert.css` | Basecoat's own: default, destructive. |
| `card--chunky/cream/flat/sky/tight` | named variants in `theme/card.css` | card edges are deliberate (rulings). |
| `progress--goal/boss/prize/sm` | custom (goal/boss bars are not ported); `sm` a size | `<progress class="progress" max value>`. |
| `table--zebra` | named variant in `theme/table.css` | |
| `.modal` + `modal--settings/orders` | `dialog` + `data-variant="sheet"` | the legacy classes stay on the element as hooks (JS, tests, the screenshot manifest), with no CSS behind them |
| `modal--simtime` | `data-variant="sheet staff"` | orange bottom edge |
| `modal--goal` (+ `--crew`, `--boosts`, `--quests`, `--ship`) | `data-variant="goal"` (+ `crew`, `boosts`, `quests`, `ship`) | variants combine as space-separated tokens |
| `modal--guide` | `data-variant="guide"` | |
| `modal--item`, `modal--sticker` | `data-variant="item"` | see-through |
| `nps-sheet` | `data-variant="orpheus"` | |
| bare `.modal` (project modal) | `dialog` (no variant) | |
| `.review-tabs` | `.tabs` + tablist `data-variant="pill"` | |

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

The close button is the round ghost `.btn.btn--ghost.shop-sheet__close.settings-sheet__close`; its one placement stylesheet is `app/assets/stylesheets/dialog.css`.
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
