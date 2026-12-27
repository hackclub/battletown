require "test_helper"

# The small phone and desktop layout fixes around a long boss name, pinned in the stylesheets themselves (the test run has no layout engine, so
# these only guard the rules). A rule that is renamed or dropped fails here.
class BossCosmeticsCssTest < ActiveSupport::TestCase
  def css(name) = Rails.root.join("app/assets/stylesheets/#{name}.css").read

  def rule(sheet, selector)
    sheet[/^\s*#{Regexp.escape(selector)} \{([^}]*)\}/, 1].to_s
  end

  test "the admin History table, a card per boss on a phone, gives its caption the whole width and lets a long name break anywhere" do
    admin = Rails.root.join("app/assets/tailwind/theme/table.css").read # the cards variant lives in the table theme
    cards = '.table[data-variant~="cards"]'
    assert_match(/display:\s*block/, rule(admin, "#{cards} caption"), "a table-caption inside a block table shrinks to about 100px")
    assert_match(/inline-size:\s*100%/, rule(admin, "#{cards} caption"))
    where = '.table:where([data-variant~="cards"])' # :where keeps the old .admin-table--cards weight, so page rules with a min-width still win
    heading = rule(admin, "#{where} tbody th[scope=row]")
    assert_match(/overflow-wrap:\s*anywhere/, heading)
    assert_match(/min-width:\s*0/, heading)
    assert_match(/min-width:\s*0/, rule(admin, "#{where} tr > *"))
    # The phone rule it must beat (break-word, min-width 8rem) comes first in the file: equal weight, so the later rule wins.
    assert_operator admin.index(".admin-table tbody th[scope=row]"), :<, admin.index("#{where} tbody th[scope=row]")
  end

  test "the profile's 'Damage to <boss name>' label breaks anywhere and may shrink, so a 60-letter name cannot widen the page" do
    stat = rule(css("profiles"), ".profile__stat dt")
    assert_match(/overflow-wrap:\s*anywhere/, stat)
    assert_match(/min-width:\s*0/, stat)
  end

  test "the 'has appeared' note is a line under the banner, in the flow, never over it or the picture" do
    announce = rule(css("dashboard"), ".stage__announce")
    assert_match(/position:\s*relative/, announce)
    assert_no_match(/position:\s*absolute/, announce, "in the flow under the banner, not positioned out of it")
  end

  # A 60-letter name wraps the banner's note to two lines. The boss's row is whatever height is left, and the ring is capped at it (a percentage needs a
  # definite height to be a percent of), so the picture shrinks instead of overflowing up under the note.
  test "the boss shrinks to the row left under the banner instead of overflowing up under it" do
    dashboard = css("dashboard")
    ring = dashboard.scan(/^\.stage__ring \{([^}]*)\}/).flatten.last.to_s
    assert_match(/block-size:\s*100%/, ring)
    assert_match(/min-block-size:\s*0/, ring)
    assert_match(/grid-template-rows:\s*auto auto minmax\(var\(--arena-min\), 1fr\)/, dashboard[/^\.stage \{[^}]*\}/m].to_s, "the stage's boss row is the one that gives way")
  end
end
