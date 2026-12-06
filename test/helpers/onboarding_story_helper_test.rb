require "test_helper"
require_relative "../support/bosses_helper"

# The two info screens that draw a week strip and a pace line must not talk about a boss ending: bosses no longer have weeks, so there is no
# "this week's boss ends" day and no boss line, and a live boss changes nothing on them.
class OnboardingStoryHelperTest < ActionView::TestCase
  include BossesHelper

  # The helpers read `answers` and `subject` from the controller; a draft user stands in for the signed-out visitor.
  def subject = @subject ||= User.new(prize_key: "tshirt", pace_minutes: 60, coding_experience: "few")
  def answers = @answers ||= Onboarding::Answers.new({}, subject)

  setup do
    make_boss
    here = self
    # the partials call the controller's helper methods on the view
    view.define_singleton_method(:answers) { here.answers }
    view.define_singleton_method(:subject) { here.subject }
  end

  test "the week strip is seven days from today with no boss marker, whatever boss is live" do
    week = onboarding_week
    assert_equal 7, week.size
    assert_equal Time.zone.today, week.first[:date]
    assert_equal [ true ] + [ false ] * 6, week.map { |day| day[:today] }
    assert_equal %i[coding date long short today], week.first.keys.sort
  end

  test "someone who usually codes on weekends gets bars on Saturday and Sunday only" do
    answers["coding_when"] = "weekends"
    assert_equal %w[Saturday Sunday], onboarding_week.select { |day| day[:coding] }.map { |day| day[:long] }.uniq.sort # the strip starts today, so on a Sunday it lists Sunday first
  end

  test "the summary screen draws the strip without a flag or any boss wording" do
    html = render(partial: "onboardings/info/summary")
    assert_select_in html, "ol.week li.week__day", 7
    assert_select_in html, ".week__flag, .week__day--boss, .week__pole, .week__cloth", 0
    assert_no_match(/boss/i, html)
  end

  test "the pace-and-date screen ends with the prize line and no boss line" do
    html = render(partial: "onboardings/info/pace_date")
    assert_no_match(/boss/i, html)
    assert_select_in html, ".hline"
  end

  test "the helpers that tied a pace to this week's boss are gone" do
    helpers = ApplicationController.helpers
    assert_not helpers.respond_to?(:onboarding_boss)
    assert_not helpers.respond_to?(:onboarding_boss_line)
    assert_not Onboarding::Story.respond_to?(:hours_before)
  end

  private

  def assert_select_in(html, selector, count = nil)
    nodes = Nokogiri::HTML5.fragment(html).css(selector)
    count ? assert_equal(count, nodes.size, selector) : assert_predicate(nodes, :any?, selector)
  end
end
