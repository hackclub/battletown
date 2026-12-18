require "test_helper"
require_relative "../support/shop_helper"
require_relative "../support/quests_helper"
require_relative "../support/hackatime_helper"
require_relative "../support/ships_test_support"

# The v2 dashboard on a phone (flag `dashboard_v2`; 390x844 is the size it is drawn for). The test run has no layout engine, so this pins what can be pinned without one:
# the markup order a phone reads and taps in (the Quests marker in the top row, the Ship button under the bar) and the rules in the stylesheets themselves (the phone
# block's sizes, the tap targets, the width budget). A rule that is renamed or dropped fails here. What only a browser can tell is listed in the last test.
class DashboardV2PhoneTest < ActionDispatch::IntegrationTest
  include ShopTestHelper
  include QuestsHelper
  include HackatimeHelper
  include ShipsTestSupport

  # The clock is pinned (the program ends on 31 Dec 2026: on the real date after it, the strip's days and the prize's need are not what these tests describe).
  NOW = Time.utc(2026, 12, 10, 12)

  setup do
    travel_to NOW
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @today = Hours::Days.today(@user)
    @user.update_columns(created_at: (@today - 30).in_time_zone("UTC"), signed_up_on: @today - 30)
    @github_client_id = Rails.configuration.x.github.client_id
    Rails.configuration.x.github.client_id = nil
  end

  teardown do
    Rails.configuration.x.github.client_id = @github_client_id
    stop_fake_hackatime
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def v2_dashboard
    Flipper.enable(:dashboard_v2)
    sign_in_as @user
    get dashboard_path
    assert_response :success
  end

  def css(name) = Rails.root.join("app/assets/stylesheets/#{name}.css").read

  # The inside of every `@media <query> { ... }` in the sheet, joined (the braces counted, so the nested rules come whole).
  def media(sheet, query)
    blocks = []
    from = 0
    while (start = sheet.index("@media #{query} {", from))
      open = sheet.index("{", start)
      depth = 0
      sheet[open..].each_char.with_index do |char, index|
        depth += 1 if char == "{"
        depth -= 1 if char == "}"
        next unless depth.zero?

        blocks << sheet[(open + 1)...(open + index)]
        from = open + index
        break
      end
    end
    flunk "no @media #{query} in the stylesheet" if blocks.empty?
    blocks.join("\n")
  end

  # The sheet with every @media block taken out (what applies at every width).
  def outside_media(sheet)
    rest = +""
    index = 0
    while index < sheet.length
      if sheet[index, 6] == "@media"
        depth = 0
        index += 1 until sheet[index] == "{"
        loop do
          depth += 1 if sheet[index] == "{"
          depth -= 1 if sheet[index] == "}"
          index += 1
          break if depth.zero?
        end
      else
        rest << sheet[index]
        index += 1
      end
    end
    rest
  end

  # The declarations of every rule with exactly this selector, joined (a sheet may state a selector more than once, e.g. under a media query).
  def rule(sheet, selector)
    sheet.scan(/^\s*#{Regexp.escape(selector)} \{([^}]*)\}/).flatten.join(" ")
  end

  def rem(declarations, property)
    declarations[/(?:\A|[\s;])#{Regexp.escape(property)}:\s*([\d.]+)rem/, 1]&.to_f
  end

  PHONE = "(max-width: 47.99rem)".freeze
  UNDER_DESKTOP = "(max-width: 63.99rem)".freeze
  UNDER_CARD = "(max-width: 89.99rem), (max-height: 46.24rem)".freeze # the Quests marker stands in for the card until the card has room beside the bar and the crowd (90rem wide, 740px tall)
  SMALL_PHONE = "(max-width: 23.74rem)".freeze

  # --- the markup ---

  test "the Quests marker stands in the top row between the streak chip and the gear, and the sheet it opens is the one in the Quests card" do
    travel_back # the quests have their own clock (travel_to with a block cannot nest)
    travel_to QuestsHelper::NOW do
      today = Hours::Days.today(@user)
      @user.update_columns(created_at: (today - 30).in_time_zone("UTC"), signed_up_on: today - 30)
      %w[easy medium hard].each { |difficulty| make_quest(starts_on: today, difficulty: difficulty) }
      Flipper.enable(:quests)
      v2_dashboard
      bar = css_select(".stage--v2 .stage__gear > .stage__gear-bar").first
      assert_equal %w[streak-chip stage__quests-open account-menu], bar.element_children.map { |node| node["class"].to_s.split.first }.first(3)
      assert_select ".stage__gear[data-controller='quest-sheet']", 1
      assert_select ".stage__gear[data-controller~='quest-sheet'] .stage__gear-bar button.stage__quests-open[data-action='quest-sheet#open'][aria-haspopup=dialog]", 1
      assert_select ".stage__gear[data-controller~='quest-sheet'] .stage__gear-flow dialog[data-quest-sheet-target=dialog]", 1, "the marker and the sheet share one controller"
      assert_select "button.stage__quests-open", 1, "the card has no button of its own any more"
      assert_select ".stage__quests .stage__quests-open", 0
      # Its name is the word and the count; the "!" is decoration.
      assert_select "button.stage__quests-open .stage__quests-glyph[aria-hidden=true]", text: "!"
      assert_select "button.stage__quests-open .stage__quests-label", text: "Quests"
      assert_select "button.stage__quests-open .stage__quests-count[data-quest-count][hidden]", text: "0"
      assert_select "[style]", 0
    end
  end

  test "the Quests marker shows the count of quests set active" do
    travel_back # the quests have their own clock (travel_to with a block cannot nest)
    travel_to QuestsHelper::NOW do
      today = Hours::Days.today(@user)
      @user.update_columns(created_at: (today - 30).in_time_zone("UTC"), signed_up_on: today - 30)
      quests = %w[easy medium hard].map { |difficulty| make_quest(starts_on: today, difficulty: difficulty) }
      ActiveQuest.create!(user: @user, quest: quests.first)
      Flipper.enable(:quests)
      v2_dashboard
      assert_select "button.stage__quests-open .stage__quests-count[data-quest-count]:not([hidden])", text: "1"
    end
  end

  test "without the quests flag there is no marker and no quest-sheet controller on the gear" do
    v2_dashboard
    assert_select ".stage__quests-open, .stage__quests, [data-controller~='quest-sheet']", 0
    assert_select ".stage__gear[data-controller]", 0
    assert_select ".stage__gear-bar > .streak-chip", 1
  end

  test "the band reads top to bottom: the project, the bar with its marks, then the Ship button, and the streak mark carries a short form for a phone" do
    @user.update_columns(pace_minutes: 60, prize_key: "tshirt")
    project = make_project(@user)
    connect_hackatime(@user)
    code(@user, @today - 1, 5 * 3600)
    v2_dashboard
    band = css_select("section.stage__next--v2").first
    parts = band.element_children.map { |node| node["class"].to_s.split.first.presence || node["id"] }
    assert_equal %w[account-menu ship-bar ship-spot], parts.first(3) # the project name is the menu button
    assert_select "section.stage__next--v2 #ship-spot a.next-step__row[href='#{new_project_ship_path(project.id)}']", 1
    # 5h before today is the ship due now: its mark stands at the start and the streak mark, too near it, is left out. With less before today the streak mark is there.
    assert_select ".ship-mark--streak", 0
    assert_select ".ship-mark--ship.ship-mark--align-start", 1
    HourEntry.where(user_id: @user.id).delete_all
    code(@user, @today - 1, 3600)
    get dashboard_path
    assert_select ".ship-mark--streak .ship-mark__label small .ship-mark__long", text: /\A\s*\d+m ·\s*\z/
    # The same words as before for everyone: the long form is the short one with its length in front.
    assert_match(/\A\d+m · \+[\d.]+%\z/, css_select(".ship-mark--streak small").first.text.strip) if css_select(".ship-mark--streak .ship-mark__long").any?
    assert_select ".ship-mark--commit small .ship-mark__long", 0
  end

  # --- the stylesheets ---

  test "the phone block gives the band's button the band's width, under the bar, and keeps the stack the phone reads in" do
    phone = media(css("dashboard_v2"), PHONE)
    row = rule(phone, ".stage--v2 .stage__next .next-step__row")
    assert_match(/inline-size:\s*100%/, row, "the Ship button is as wide as the band")
    assert_match(/min-inline-size:\s*0/, row, "its desktop minimum (14rem) is gone")
    assert_match(/justify-items:\s*stretch/, rule(phone, ".stage--v2 .stage__next .next-step:not(.next-step--open)"))
    # The desktop rules these beat come first in the file: equal weight, so the later rule wins.
    sheet = css("dashboard_v2")
    assert_operator sheet.index(".stage--v2 .stage__next .next-step__row {"), :<, sheet.index("@media #{PHONE} {")
    # The boss: the name's pill over a shorter bar, about 300px wide; the band's bar and labels are smaller.
    assert_match(/--bar-h:\s*2\.125rem/, phone)
    assert_match(/inline-size:\s*min\(100%,\s*18\.75rem\)/, rule(phone, ".stage.stage--v2 .stage__top"))
    assert_equal 1.375, rem(rule(phone, ".stage--v2 .meter--ship"), "--progress-height")
    assert_match(/display:\s*none/, rule(phone, ".stage--v2 .ship-mark__due, .stage--v2 .ship-mark__long"))
    assert_match(/display:\s*none/, rule(phone, ".stage--v2 .streak-chip__sub"), "the compact chip drops its second line")
  end

  test "the strip keeps three days on a phone and the prize's cell is the same size as a day (its picture hangs below it)" do
    sheet = css("dashboard_v2")
    # The container queries that drop the other days (the strip's own row on a phone is narrower than 36rem).
    assert_match(/@container stage-week \(max-width: 36rem\) \{ \.stage--v2 \.week-day--mid \{ display: none; \} \}/, sheet)
    assert_match(/@container stage-week \(max-width: 45rem\) \{ \.stage--v2 \.week-day--far \{ display: none; \} \}/, sheet)
    stage = rule(media(sheet, PHONE), ".stage.stage--v2")
    day, today, prize = %w[--day --day-today-w --prize-cell].map { |property| rem(stage, property) }
    assert_equal day, prize, "the prize's cell is the size of a day, so it pushes nothing down"
    assert_operator today, :>, day
    assert_operator day, :>=, 2.75, "a day is a button: at least the tap size"
    assert_match(/grid-template-areas:\s*"hud gear" "week week"/, rule(media(sheet, UNDER_DESKTOP), ".stage.stage--v2"), "the strip has a row of its own under 64rem")
  end

  test "at 320px the strip (three days, the dots and the prize's cell) fits the 18rem inside the stage's edges, so the prize's cell is not clipped" do
    sheet = css("dashboard_v2")
    small = rule(media(sheet, SMALL_PHONE), ".stage.stage--v2")
    day, today, prize = %w[--day --day-today-w --prize-cell].map { |property| rem(small, property) }
    assert day && today && prize, "the small phone sets the strip's sizes"
    assert_operator day, :>=, 2.75, "a day is still at least the tap size"
    phone = media(sheet, PHONE)
    gap = rem(rule(phone, ".stage--v2 .week__days"), "gap")
    outer = rem(rule(phone, ".stage--v2 .stage__week"), "gap")
    dots = 3 * rem(rule(phone, ".stage--v2 .week__dots i"), "inline-size") + 2 * rem(rule(phone, ".stage--v2 .week__dots"), "gap") + 2 * 0.1875
    total = 2 * day + today + 2 * gap + 2 * outer + dots + prize
    assert_operator total, :<=, 18.0, "the strip is #{total}rem wide"
  end

  test "from 64rem the Quests card hangs to the left of its column: the flow's one track is the column wide, so the card (22 to 26rem) never runs off the window's right edge" do
    desktop = media(css("dashboard_v2"), "(min-width: 64rem)")
    flow = rule(desktop, ".stage--v2 .stage__gear-flow")
    assert_match(/grid-template-columns:\s*minmax\(0, 1fr\)/, flow, "one track exactly as wide as the column, not as wide as the card")
    assert_match(/justify-items:\s*unsafe end/, flow, "an overflowing card hangs leftwards from the column's right edge")
    assert_match(/justify-self:\s*end/, rule(desktop, ".stage--v2 .stage__quests"))
  end

  test "the Quests marker is a 44px round button below 90rem or under 740px tall, and nothing outside that block can show it on a desktop (quests.css hides it there)" do
    sheet = css("dashboard_v2")
    marker = rule(media(sheet, UNDER_CARD), ".stage--v2 .stage__quests-open")
    # One size and one corner for the whole corner family (the chip, the gear, this marker): --chip-h, never under the tap size (dashboard.css, `.stage__gear`).
    assert_match(/inline-size:\s*var\(--chip-h\)/, marker)
    assert_match(/block-size:\s*var\(--chip-h\)/, marker)
    assert_match(/border-radius:\s*var\(--chip-radius\)/, marker)
    assert_equal "2.75rem", css("tokens")[/--tap-size:\s*([\d.]+rem)/, 1]
    chip_sizes = css("dashboard").scan(/--chip-h:\s*([\d.]+)rem/).flatten.map(&:to_f)
    assert_equal 2, chip_sizes.size, "a desktop size and a phone size"
    assert_operator chip_sizes.min, :>=, 2.75, "the corner's controls stay 44px or taller"
    # A rule for the marker outside the under-90rem block would beat quests.css's `display: none` from 64rem.
    assert_no_match(/\.stage__quests-open/, outside_media(sheet), "marker rules sit inside the under-90rem block")
    assert_match(/\.stage__quests-open \{ display: none; \}/, css("quests"), "quests.css hides the button from 64rem; dashboard_v2.css brings it back up to 90rem")
    # The count's [hidden] must still win at zero: the v2 rule does not set a display.
    assert_no_match(/display:/, rule(media(sheet, UNDER_CARD), ".stage--v2 .stage__quests-count"))
    # Its caption is part of the button (tapped too) and the count is readable: dark type on the green.
    assert_match(/position:\s*absolute/, rule(media(sheet, UNDER_CARD), ".stage--v2 .stage__quests-label"))
    assert_match(/color:\s*var\(--color-navy\)/, rule(media(sheet, UNDER_CARD), ".stage--v2 .stage__quests-count"))
  end

  test "the other controls of the top row stay at the tap size on a phone: the gear, the chip, the days" do
    assert_match(/width:\s*var\(--tap-size\)/, rule(css("account_menu"), ".account-menu__button"))
    sheet = css("dashboard_v2")
    assert_match(/block-size:\s*var\(--chip-h\)/, rule(sheet, ".stage--v2 .streak-chip"), "the chip is as tall as the gear (--chip-h, 44px or more: see the Quests marker test)")
    assert_match(/inline-size:\s*var\(--chip-h\)/, rule(css("dashboard"), ".stage__gear .account-menu__button--gear"))
    phone = media(sheet, PHONE)
    assert_no_match(/(?:min-)?block-size/, rule(phone, ".stage--v2 .streak-chip"), "the phone's compact chip only trims its padding")
    assert_operator rem(rule(phone, ".stage--v2 .streak-chip__disc"), "block-size"), :<=, 2.75
  end

  test "no horizontal scroll: the stage clips, every part of the top row can shrink, and a small phone gives up width before it overflows" do
    assert_match(/overflow:\s*hidden/, css("dashboard")[/^\.stage \{[^}]*\}/m].to_s, "the stage never lets the page scroll sideways")
    sheet = css("dashboard_v2")
    assert_match(/minmax\(0,\s*1fr\)\s+auto/, rule(sheet, ".stage.stage--v2")[/grid-template-columns:[^;]*/].to_s, "the left column can be narrower than its content")
    assert_match(/min-inline-size:\s*0/, rule(sheet, ".stage--v2 .stage__hud"))
    assert_match(/min-inline-size:\s*0/, rule(sheet, ".stage--v2 .stage__week"))
    assert_match(/column-gap:/, rule(media(sheet, PHONE), ".stage.stage--v2"))
    small = media(sheet, SMALL_PHONE)
    assert_operator rem(rule(small, ".stage--v2 .stage__coins .item-tag"), "min-inline-size"), :<, 7, "the coin tag is narrower than the phone's 7rem"
    assert_match(/display:\s*none/, rule(small, ".stage--v2 .ship-mark:not(.ship-mark--ship) .ship-mark__label small"), "the marks' second lines would touch")
  end

  test "the phone rules are media queries on the app's own breakpoints, never a body class" do
    sheet = css("dashboard_v2")
    assert_no_match(/body\.m\b|\.m\s/, sheet)
    queries = sheet.scan(/@media ([^{]+) \{/).flatten.uniq
    assert_includes queries, PHONE
    assert_includes queries, UNDER_DESKTOP
    # 48rem, 64rem and the ship pop-up's own 40rem and 30rem; nothing in pixels.
    assert_empty queries.grep(/\d+px/)
  end

  # What only a layout engine can confirm (the QA slice does it in a browser at 390x844 and 360x780): the page never scrolls sideways (no horizontal scrollbar and nothing
  # cut off at the right edge of the top row, with a 5-digit coin balance too); the labels of the bar's marks do not touch; the Quests caption clears the strip and the
  # sticker plate; the boss bar's pill holds a 60-letter name; the band fits the window with the Ship button in view; the taps land on what they look like they hit.
end
