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

The close button is `.btn.shop-sheet__close[data-variant=close]` (the round ghost button; its look is the button theme, only its placement is in the stylesheet) (`app/assets/stylesheets/dialog.css`).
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
