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
