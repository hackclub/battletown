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
