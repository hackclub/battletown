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
| `.slab-btn` | custom, never `.btn` | unchanged. |
| `badge` (bare) / `badge--primary/success/warning/danger/info/muted/active` | `badge` + `data-variant="plain"` (bare cream pill) / `primary` (active too) / `success` / `warning` / `destructive` / `info` / `muted` | ported in bcp/surfaces: `theme/badge.css`. No attribute = the theme default (pink), so every bare badge says `plain`. Helpers (`admin_badge`, `*_BADGES` constants) now carry the variant name, not a class. |
| `alert--success/warning/danger`, `alert__title` | `data-variant="success|warning|destructive"` (no attribute = info), `data-title` on the title element | ported: `theme/alert.css`. `alert--error` had no CSS (dropped). `.error-summary` is an alert with `data-variant="destructive"` plus its own rules in the theme. `.flash` and toasts are the overlays package. |
| `card--chunky/cream/flat/sky`, `card--cream card--flat`, `card--tight`, `card__title`, `card__media` | `data-variant="chunky|cream|flat|sky|cream-flat"`, `data-size="sm"`, `card-title`, `card-media` | ported: `theme/card.css`. Staff edges are the named grounds `admin` / `dev` / `review` (applied by `.admin-page` etc. or by attribute). |
| `progress`, `progress__head/label/text/bar`, `progress--goal/boss/prize/ship/sm` | game bars: `meter`, `meter__head/label/text/bar`, `meter--goal/boss/prize/ship/sm` (custom, components.css, not Basecoat). Plain bars: `<progress class="progress" max value>` (`data-variant="admin"` for the metrics bar) | ported: `theme/progress.css`. The goal, boss, ship, free-sticker and landing bars are custom and only renamed. |
| `empty__title/text/actions` | `<div class="empty"><header><h2>..</h2><p>..</p></header><footer>..</footer></div>` | ported: `theme/empty.css`. A bare `<p class="empty">` stays (two in admin/nps): on the header/footer contract its text would turn from navy to the muted color, a visible change (open pick). |
| `table-wrap`, `table--zebra` | `table-container`, `data-variant="zebra"` | ported: `theme/table.css`. `.num` stays a cell helper. |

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
