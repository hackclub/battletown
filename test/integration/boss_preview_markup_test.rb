require "test_helper"
require_relative "../support/unshipped_hours_helper"
require_relative "../support/profiles_helper"

# The health bar's lighter segment as served and as styled (app/views/dashboard/_stage.html.erb, dashboard.css): decoration for the eyes, said once in
# words for everybody else, and still when the person asked for no motion.
class BossPreviewMarkupTest < ActionDispatch::IntegrationTest
  include ProfilesHelper # sign_in_as; its make_project(user, name) is overridden by the one below, so this must come first
  include UnshippedHoursHelper

  CSS = Rails.root.join("app/assets/stylesheets/dashboard.css").read

  setup do
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 1, 1), signed_up_on: Date.new(2026, 1, 1))
    @boss = make_boss(hp: 100, hp_per_hour_milli: 1_000) # a shipped hour is 1%
  end

  teardown { reset_omniauth }

  def stage
    sign_in_as @user
    get dashboard_path
    assert_response :success
  end

  # The text of the last rule that starts with `selector` ({ ... } without nested braces): the one the cascade ends on.
  def rule(selector) = CSS.scan(/^#{Regexp.escape(selector)}\s*\{([^}]*)\}/m).last&.first.to_s

  # The first reduced-motion block: the text between its braces.
  def motion_block
    start = CSS.index("@media (prefers-reduced-motion: no-preference) {")
    depth = 0
    finish = (CSS.index("{", start)...CSS.length).find do |index|
      depth += 1 if CSS[index] == "{"
      depth -= 1 if CSS[index] == "}"
      depth.zero?
    end
    CSS[start..finish]
  end

  # ---- the markup ----

  test "with a segment: an aria-hidden span in the health bar, its numbers as data, the sentence in the hidden summary" do
    unshipped_projects(3) # 6 hours: 6 HP of 100, 6%
    stage

    assert_select ".stage__health .stage__bar-wrap > .progress__bar.stage__bar[aria-describedby=stage-boss-summary][value='100']"
    assert_select ".stage__bar-wrap > .stage__preview-lane[aria-hidden=true] > .stage__preview[data-left='100'][data-percent='6'][data-boss-fighters-target=preview]", 1
    assert_select ".stage__preview[hidden]", 0
    assert_select ".stage__preview", text: ""
    assert_select "#stage-boss-summary.visually-hidden", text: /Boss at full health, no hits yet, 100 of 100 HP left\. If everyone shipped the hours they have coded so far, the boss would lose about 6 more HP, 6% of its health\./
    assert_select "#stage-boss-summary[aria-live], [aria-live] #stage-boss-summary", 0, "not announced on every refresh"
    assert_select ".stage__preview-lane ~ .stage__plates", 1, "the plates are painted over it"
  end

  test "without a segment the span is there but hidden, and the summary is only the summary" do
    unshipped_project("tiny", seconds: 600) # under the minimum a ship needs: nothing counts
    stage

    assert_select ".stage__preview-lane[aria-hidden=true] > .stage__preview[hidden][data-percent='']", 1
    assert_select "#stage-boss-summary", text: "Boss at full health, no hits yet, 100 of 100 HP left."
  end

  test "the segment has a card a pointer, a tap or the keyboard opens, with the sentence in words" do
    unshipped_projects(3)
    stage

    assert_select ".stage__bar-wrap > .stage__preview-tip-lane[data-boss-fighters-target=previewHit] > button.stage__preview-hit[type=button]", 1
    assert_select ".stage__preview-tip-lane:not([hidden]) .stage__preview-tip[role=tooltip] [data-boss-fighters-target=previewTip]", text: "6 HP coded, not shipped yet"
    assert_select ".stage__preview-tip .stage__tip-title", 0, "the card is one line, with no separate title"
    assert_match(/the boss would lose about 6 more HP, 6% of its health/, css_select(".stage__preview-hit").first["aria-label"], "the button carries the full sentence")
  end

  test "without a segment its card is hidden too" do
    unshipped_project("tiny", seconds: 600)
    stage

    assert_select ".stage__preview-tip-lane[hidden]", 1
  end

  test "a segment that would be enough says so, and the bar leaves it where the damage ends" do
    ship_damage(users(:new_user), 95 * HOUR) # 95% dealt
    unshipped_projects(3, seconds: 5 * HOUR)
    stage

    assert_select ".stage__preview[data-left='5'][data-percent='5']", 1
    assert_select "#stage-boss-summary", text: /Everyone's unshipped hours together would be enough to defeat the boss\./
  end

  test "nothing in the markup names anybody or carries a style attribute (the CSP has none)" do
    unshipped_projects(3)
    stage

    assert_no_match(/\sstyle=/, css_select(".stage__health").to_s)
    assert_not_includes response.body, "private.example.org"
    assert_select ".stage__preview *", 0
  end

  test "the poll's numbers are what the page was drawn with" do
    unshipped_projects(3)
    stage
    page_percent = css_select(".stage__preview").first["data-percent"].to_i
    get boss_fighters_path
    assert_equal page_percent, JSON.parse(response.body).dig("preview", "percent")
  end

  # ---- the style sheet ----

  test "the stripes never animate, and the width glides only inside the reduced-motion block" do
    block = motion_block
    assert_match(/\.stage__preview\s*\{[^}]*transition:[^}]*inline-size[^}]*\}/m, block)
    assert_no_match(/stage-preview-march/, CSS, "the stripes' animation is gone, keyframes and rule")
    assert_no_match(/\.stage__preview\s*\{[^}]*\banimation\s*:/m, CSS)
    outside = CSS.sub(block, "")
    assert_no_match(/\banimation\s*:|\btransition\s*:/, outside)
    assert_no_match(/\.stage__preview[^{]*\{[^}]*\b(animation|transition)\s*:/, outside)
  end

  test "without motion it is still a lighter, striped segment with a dashed edge: not told by opacity alone" do
    base = rule(".stage__preview")
    assert_match(/background-image:\s*linear-gradient/, base)
    assert_match(/border-inline-start:\s*2px dashed/, base)
    lane = rule(".stage__preview-lane")
    assert_match(/clip-path:\s*polygon\(5% 0, 95% 0, 100% var\(--bar-h\), 100% 100%, 0 100%, 0 var\(--bar-h\)\)/, lane, "it leans with the bar: the lane has the bar's own slanted shape, and the same straight foot")
    assert_match(/grid-area:\s*bar/, lane, "in the bar's own cell, over it")
    assert_match(/pointer-events:\s*none/, lane)
    assert_match(/^\.stage__preview\[hidden\]\s*\{\s*display:\s*none/m, CSS)
  end

  test "the bar, the lane and the plates share one grid cell, or the lane lands in a row of its own with no height" do
    # A grid item with a definite place pushes every auto-placed sibling into the next row: the bar must be placed too. Found in Chrome: without
    # this the segment was 0px tall above the bar. (system test: boss_preview_test.rb)
    assert_match(/grid-area:\s*bar/, rule(".stage__bar-wrap > .stage__bar"))
    assert_match(/grid-area:\s*bar/, rule(".stage__preview-lane"))
    assert_match(/grid-template-areas:\s*"bar"/, rule(".stage__bar-wrap"))
  end

  test "the banner's blocks hug their content, so the row beside the gear column cannot stretch the wrap and float the slab below the bar" do
    # The stage's top row is as tall as the gear column (gear + sticker plate). Stretched, that height went through .stage__top and .stage__health into the
    # wrap, whose bottom is where the slab is drawn (seen in Safari with an empty "has appeared" note: a 16px gap of sky between bar and slab).
    assert_match(/align-self:\s*start/, rule(".stage__top"))
    assert_match(/align-content:\s*start/, rule(".stage__top"))
    assert_match(/align-self:\s*start/, rule(".stage__health"))
    assert_match(/align-self:\s*start/, rule(".stage__bar-wrap"))
  end

  test "its width and place are percents of the bar's own box (the lane, which is the bar's size and shape), so it can never pass the bar" do
    base = rule(".stage__preview")
    assert_match(/position:\s*absolute/, base)
    assert_match(/inset-inline-start:\s*calc\(100% \* \(var\(--left\) - var\(--preview\)\) \/ 100\)/, base)
    assert_match(/inline-size:\s*calc\(100% \* var\(--preview\) \/ 100\)/, base)
    assert_match(/block-size:\s*calc\(var\(--bar-h\) \+ var\(--bar-edge\)\)/, rule(".stage__preview-lane"), "the lane is exactly as tall as the bar, which reaches down to the floor of the lips")
  end

  test "the segment is LIGHTER than the health fill, can be told from the fill and from the track, and its edge and the plates' words read on it" do
    track = over(DesignSystem::Tokens.resolve("--color-hp-empty"), DesignSystem::Tokens.resolve("--color-ink-blue"), 0.55) # .stage__health --stage-track
    fill = DesignSystem::Tokens.resolve("--color-hp-fill")
    cream = DesignSystem::Tokens.resolve("--color-primary-contrast")
    deep = DesignSystem::Tokens.resolve("--color-hp-outline")
    # The stripes are cream washes over whatever is under the segment: the pink fill (it lies over the health left), never the dark track.
    light, dark = %w[--preview-a --preview-b].map do |name|
      share = rule(".stage__preview")[/#{name}:\s*color-mix\(in srgb, var\(--color-primary-contrast\) (\d+)%, transparent\)/, 1].to_f / 100
      assert_operator share, :>, 0, "#{name} is a see-through cream wash"
      over(cream, fill, share)
    end

    [ light, dark ].each do |stripe|
      assert_operator luminance(stripe), :>, luminance(fill), "lighter than the health it is made of"
      assert_operator DesignSystem::Contrast.ratio(stripe, fill), :>=, 1.3, "against the fill"
      assert_operator DesignSystem::Contrast.ratio(stripe, track), :>=, 3, "against the empty track"
      assert_operator DesignSystem::Contrast.ratio(deep, stripe), :>=, DesignSystem::Contrast::LARGE, "the dashed edge against the stripe"
    end
    assert_operator DesignSystem::Contrast.ratio(light, dark), :>, 1.1, "the stripes differ"
    assert_match(/border-inline-start:\s*2px dashed var\(--color-hp-outline\)/, rule(".stage__preview"))
    # Cream on the light stripes would not read, so the plates' words are outlined in the deep pink: that is what they are read against.
    assert_operator DesignSystem::Contrast.ratio(cream, deep), :>=, DesignSystem::Contrast::TEXT
    plate = rule(".stage__plate")
    assert_match(/-webkit-text-stroke:\s*0\.\d+em color-mix\(in srgb, var\(--color-hp-outline\)/, plate)
    assert_match(/paint-order:\s*stroke fill/, plate)
  end

  test "the segment is static stripes, with no shimmer and no animation" do
    base = rule(".stage__preview")
    assert_match(/background-image:\s*linear-gradient\(45deg/, base, "the stripes")
    assert_no_match(/100deg/, base, "no shimmer layer")
    assert_no_match(/\banimation\s*:/, base)
  end

  # ---- the phone layout ----

  test "the note is under the bar and outside the health block, so the plates (which sit over the bar) never reach it" do
    stage

    assert_select ".stage__bar-wrap > .stage__plates .stage__plate", 2
    assert_select ".stage__bar-wrap .stage__announce", 0
    assert_select ".stage__health .stage__announce", 0
    assert_select ".stage__top > .stage__health + .stage__announce", 1
  end

  test "the plates are placed over the bar's own box, not over the whole health block" do
    plates = rule(".stage__bar-wrap > .stage__plates")
    assert_match(/grid-area:\s*bar/, plates)
    assert_match(/position:\s*static/, plates, "no longer pinned to the corners of the whole health block")
    assert_no_match(/position:\s*absolute|inset:/, rule(".stage__health"))
  end

  test "on a phone the name has its own lines above the bar and wraps; only the short HP text stays on the bar" do
    narrow = CSS[/@media \(max-width: 47\.99rem\) \{\s*\.stage__bar-wrap \{.*?^\}/m].to_s
    assert_match(/grid-template-areas:\s*"name" "bar"/, narrow)
    assert_match(/\.stage__bar-wrap > \.stage__plates\s*\{\s*display:\s*contents/, narrow, "the plates stop being a box, so each plate is placed on its own")
    assert_match(/\.stage__bar-wrap \.stage__plate--name\s*\{[^}]*grid-area:\s*name/m, narrow)
    assert_match(/\.stage__plate--name \.stage__plate-text\s*\{[^}]*white-space:\s*normal[^}]*overflow-wrap:\s*anywhere/m, CSS, "a 60-letter name breaks inside a word")
    assert_match(/\.stage__bar-wrap \.stage__plate\s*\{[^}]*grid-area:\s*bar/m, narrow, "the HP text stays on the bar")
    cream_on_deep = DesignSystem::Contrast.ratio(DesignSystem::Tokens.resolve("--color-primary-contrast"), DesignSystem::Tokens.resolve("--color-hp-outline"))
    assert_operator cream_on_deep, :>=, DesignSystem::Contrast::TEXT, "the name's plate"
    assert_match(/background:\s*var\(--color-hp-outline\)/, narrow)
  end

  # ---- the layers: what was missing in the owner's screenshot (an empty pink trapezoid) ----

  # The bar is clipped to a slanted shape, and a clip-path makes it a stacking context that paints ABOVE any plain in-flow sibling. The plates, static with no
  # z-index, were painted under it: all the markup was there and nothing showed. Only a browser really paints, so this pins the things that make the order right
  # (found by hand in Chrome at 1786px, 1440px and 390px).
  test "the banner is a slab: a straight darker side under the bar's flat bottom, its ends under the bottom corners (the same technique as .slab-btn)" do
    foot = rule(".stage__bar-wrap::before")
    assert_match(/color-mix\(in oklab, var\(--color-hp-fill\) 87%, black\)/, foot, "the health left's own pink, darker, as the raised button does it")
    assert_match(/color-mix\(in oklab, var\(--depth-pending\) 87%, black\)/, foot, "the pending damage's lip is a darker shade of its own (stripe) pink")
    assert_no_match(/--color-hp-empty/, foot, "the lost health has no lip")
    assert_no_match(/clip-path/, foot, "a plain box: no slant, so no end can stick out past the bottom corners")
    assert_match(/inset:\s*calc\(100% - 1px\) 0 calc\(var\(--bar-edge\) \* -1\)/, foot, "from the bar's bottom edge, full width, --bar-edge deep")
    assert_no_match(/grid-area/, foot, "no grid area: its box is the whole wrap, so it cannot be placed from a row that is taller than the bar")
    assert_match(/grid-template-rows:\s*var\(--bar-h\)/, rule(".stage__bar-wrap"), "the bar's row is fixed to the bar's height, so the wrap's bottom is the bar's bottom")
    assert_match(/z-index:\s*-1/, foot, "behind the bar, inside the box (the box isolates its layers)")
    assert_no_match(/blur|drop-shadow/, foot + rule(".stage__health"))
  end

  test "the plates come after the bar and the lighter segment in the markup, and are placed above both by z-index" do
    stage

    assert_select ".stage__bar-wrap > progress.stage__bar ~ .stage__preview-lane ~ .stage__plates .stage__plate-text", 2
    assert_select ".stage__bar-wrap > .stage__plates .stage__plate-text[data-boss-fighters-target=name]", text: @boss.name
    assert_select ".stage__bar-wrap > .stage__plates .stage__plate-text[data-boss-fighters-target=plate]", text: "100/100"

    layer = ->(selector) { rule(selector)[/z-index:\s*(\d+)/, 1].to_i }
    assert_match(/clip-path:\s*polygon/, rule(".stage .stage__bar"), "the bar is clipped, which is why it is a stacking context above plain siblings")
    assert_operator layer.(".stage__preview-lane"), :>, layer.(".stage__bar-wrap > .stage__bar"), "the segment lies on the bar"
    assert_operator layer.(".stage__bar-wrap .stage__plate"), :>, layer.(".stage__preview-lane"), "the plates lie on both"
    assert_match(/position:\s*(relative|absolute)/, rule(".stage__bar-wrap .stage__plate"), "z-index only counts on a positioned box (or a grid item), and a plate is placed on its own on a phone")
    assert_match(/isolation:\s*isolate/, rule(".stage__bar-wrap"), "the layers stay inside the box")
  end

  test "no rule hides the plates' words: they are the cream colour, not hidden, not clipped away, not transparent" do
    plate = CSS.scan(/^\.stage__plate\s*\{([^}]*)\}/m).flatten.join(" ") # every rule for it, not only the last
    assert_match(/color:\s*var\(--color-primary-contrast\)/, plate)
    assert_no_match(/(display:\s*none|visibility:\s*hidden|opacity:\s*0|color:\s*transparent|font-size:\s*0)/, plate)
    assert_no_match(/(display:\s*none|visibility:\s*hidden|opacity:\s*0|clip-path|overflow:\s*hidden)/, rule(".stage__plates"))
  end

  test "a boss left by the migration before the cutover (a plain name, no picture, 1 HP an hour) has a name and an HP plate like any other" do
    @boss.update_columns(name: "Boss 1", hp: 168, hp_per_hour_milli: 1_000, boss_image_id: nil)
    ship_damage(users(:new_user), 5 * HOUR)
    stage

    assert_select ".stage__plate-text[data-boss-fighters-target=name]", text: "Boss 1"
    assert_select ".stage__plate-text[data-boss-fighters-target=plate]", text: "163/168"
    assert_select ".stage__plate-text:empty", 0
  end

  test "on a wide screen a name cut short keeps its whole text in the tooltip" do
    boss = Bosses::Current.live
    boss.update_columns(name: "Gary the Garbage Collector of the Eternal Stack Overflow")
    stage

    assert_select ".stage__plate--name .stage__plate-text[title='Gary the Garbage Collector of the Eternal Stack Overflow']", 1
    assert_match(/\.stage__plate-text\s*\{[^}]*text-overflow:\s*ellipsis/m, CSS)
  end

  def luminance(hex) = DesignSystem::Contrast.luminance(hex)

  def rgb(hex) = hex.delete("#").scan(/../).map { |pair| pair.to_i(16) }

  def blend(channels) = "##{channels.map { |channel| format('%02x', channel.round) }.join}"

  def mix_channel(first, second, share) = rgb(first).zip(rgb(second)).map { |a, b| a * share + b * (1 - share) }

  # `top` laid over `bottom` at `share` opacity, as a hex colour.
  def over(top, bottom, share) = blend(mix_channel(top, bottom, share))
end
