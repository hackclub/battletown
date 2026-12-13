require "test_helper"
require_relative "../support/fighters_helper"
require_relative "../support/profiles_helper"

# The fighters drawn around the boss on the dashboard (app/views/dashboard/_stage.html.erb and _fighter.html.erb), as served.
class BossStageTest < ActionDispatch::IntegrationTest
  include FightersHelper
  include ProfilesHelper

  setup do
    @user = users(:onboarded)
    @today = Time.current.utc.to_date
    @user.update_columns(created_at: (@today - 30).in_time_zone("UTC"), signed_up_on: @today - 30)
    @boss = make_boss(hp: 100, hp_per_hour_milli: 1_000)
  end

  teardown { reset_omniauth }

  # A person who coded in the last day (the real clock: the page counts back from now).
  def live(key, **args) = fighter(key, now: Time.current, **args)

  def stage
    sign_in_as @user
    get dashboard_path
    assert_response :success
  end

  test "at most 12 circles are drawn however many coded, and the counts are everybody's" do
    15.times { |index| live("many#{index}", seconds: 900 + (index * 60)) }
    live("shipper", seconds: 900).tap { |shipper| ship_damage(shipper, 3600, on: Time.current) }
    stage

    assert_select ".stage__crowd > li.stage__fan:not(.stage__fan--you)", 12
    assert_select ".stage__arena p.visually-hidden", /16 people coded in the last day\. 1 of them shipped\./
    assert_select "li.stage__fan--p1.stage__fan--hit-ship", 1, "the shipper is first"
    (1..12).each { |slot| assert_select "li.stage__fan--p#{slot}", 1 }
  end

  test "size classes come from the minutes, hit classes from what they did" do
    ada = live("ada", seconds: 2 * 3600, name: "Ada")
    ship_damage(ada, 3600, on: Time.current)
    live("steady", seconds: 3600, name: "Bo")
    live("warm", seconds: 1500)
    live("tiny", seconds: 900)
    live("huge", seconds: 5 * 3600)
    stage

    assert_select "li.stage__fan--s4.stage__fan--hit-ship", 1
    assert_select "li.stage__fan--s3.stage__fan--hit-code", 1
    assert_select "li.stage__fan--s1:not(.stage__fan--hit-ship):not(.stage__fan--hit-code):not(.stage__fan--you)", 2, "under the daily goal: no hit"
    assert_select "li.stage__fan--s5.stage__fan--hit-code", 1
    assert_select "li.stage__fan--s1.stage__fan--hit-ship, li.stage__fan--s1.stage__fan--hit-code", 0
  end

  test "every player with a Slack account is a link to their Slack profile in a new tab, named by their chosen name or a generated handle" do
    ada = live("ada", seconds: 3600, name: "Ada")
    plain = live("plainone", seconds: 1800)
    stage

    assert_select ".stage__crowd .stage__fan:not(.stage__fan--you) .stage__fighter", 2
    assert_select ".stage__crowd a.stage__fighter.avatar[href=?][target=_blank][rel=noopener]", "https://hackclub.enterprise.slack.com/team/#{ada.slack_id}", text: "A"
    assert_select ".stage__crowd a.avatar--tone-#{Profiles::Presenter.tone_for(ada.public_slug)}[href=?]", "https://hackclub.enterprise.slack.com/team/#{ada.slack_id}", 1
    handle = PublicProfile.handle_for(plain.public_slug)
    assert_select ".stage__crowd a.stage__fighter[href=?]", "https://hackclub.enterprise.slack.com/team/#{plain.slack_id}", text: handle.first
    assert_select ".stage__tip-title", text: handle
    assert_select ".stage__crowd a[href*='/players/']", 0, "no profile pages are linked"
    plain.update_columns(slack_id: nil)
    Rails.cache.clear
    stage
    assert_select ".stage__crowd .stage__fan:not(.stage__fan--you) span.stage__fighter--anonymous", 1, "no Slack account: not a link"
  end

  test "the aria-label is the words of the hover and focus card (a name and what they coded), and the card is hidden from assistive tech so nothing is said twice" do
    ada = live("ada", seconds: 7200, name: "Ada")
    ship_damage(ada, 3600, on: Time.current)
    other = live("closed", seconds: 3600)
    stage

    assert_select "a.stage__fighter[aria-label=?]", "Ada: coded about 2 h in the last day."
    assert_select "a.stage__fighter[aria-label=?]", "#{PublicProfile.handle_for(other.public_slug)}: coded about 1 h in the last day."
    css_select(".stage__fan:not(.stage__fan--you)").each do |fan|
      circle = fan.at_css(".stage__fighter")
      tip = fan.at_css(".stage__tip")
      assert_nil circle["aria-describedby"], "the label already says it"
      assert_equal "true", tip["aria-hidden"]
      assert_equal circle["aria-label"].delete(":,."), tip.text.squish.delete(":,.")
    end
    assert_select ".stage__tip .stage__tip-title", "Ada"
    assert_select ".stage__tip .stage__tip-hint", 0
    assert_no_match(/warming up|Click to see/, response.body)
  end

  test "your own circle says it is you only in its label for assistive tech: no visible 'you' and no ring" do
    @user.update!(profile_name: "Me")
    code_ago(@user, 1800, now: Time.current)
    live("other", seconds: 1800, name: "Zed")
    stage

    assert_select "li.stage__fan--you", 1
    assert_select ".stage__you", 0, "no visible 'you' label"
    assert_no_match(/stage__fan--you \.stage__fighter\s*\{/, Rails.root.join("app/assets/stylesheets/dashboard.css").read, "no ring on your circle")
    assert_select "li.stage__fan--you [aria-label^=?]", "You: coded about 30 min"
  end

  test "you are always on the stage in front of the boss's feet, even when you have not coded in the last day" do
    live("other", seconds: 1800, name: "Zed")
    stage

    assert_select "li.stage__fan--you.stage__fan--p0", 1
    assert_select "li.stage__fan--you [aria-label=?]", "You: haven't coded in the last day yet."
    assert_select ".stage__fan:not(.stage__fan--you)", 1
  end

  test "you coded but are not one of the twelve drawn (a busy day): your own circle says what you coded, never that you haven't" do
    13.times { |index| live("busy#{index}", seconds: 3600 + (index * 600)) }
    code_ago(@user, 1920, now: Time.current) # 32 minutes: less than all thirteen, so not one of the twelve
    stage

    assert_select "li.stage__fan--you", 1
    assert_select "li.stage__fan--you [aria-label=?]", "You: coded about 30 min in the last day."
    assert_select "li.stage__fan--you.stage__fan--p0", 1, "still in front of the boss's feet"
    assert_no_match(/haven't coded/, response.body)
  end

  test "the viewer's own totals count their ships and coded time the same way the circles do, and are zero for someone who did nothing" do
    seconds, shipped = Bosses::Fighters.own_totals(@user, nil)
    assert_equal [ 0, false ], [ seconds, shipped ]

    code_ago(@user, 2400, now: Time.current, ago: 2.hours)
    code_ago(@user, 600, now: Time.current, ago: 26.hours, date: Time.current.utc.to_date - 1) # recorded more than a day ago: not in the window
    seconds, = Bosses::Fighters.own_totals(@user, nil)
    assert_equal 2400, seconds
  end

  test "nobody coded in the last day: no circles and no visible text, only the hidden sentence for assistive tech" do
    stage

    assert_select ".stage__crowd .stage__fan:not(.stage__fan--you)", 0
    assert_select ".stage__quiet", 0
    assert_select ".stage__arena p:not(.visually-hidden)", 0, "nothing printed over the boss"
    assert_select ".stage__arena p.visually-hidden[data-boss-fighters-target='arena']", text: /\ANobody has coded in the last day\. Be the first to hit it\./, count: 1
  end

  test "someone who coded 25 hours ago is not drawn" do
    live("stale", seconds: 1800, ago: 25.hours)
    stage

    assert_select ".stage__crowd .stage__fan:not(.stage__fan--you)", 0
    assert_select ".stage__quiet", 0
    assert_select ".stage__arena p.visually-hidden", text: /Nobody has coded in the last day/, count: 1
  end

  test "a boss that has taken all its damage but whose defeat is not recorded yet still renders the stage, at 0 HP left" do
    ship_damage(users(:new_user), 100 * HOUR)
    stage

    assert_select ".stage.stage--in-progress[data-boss-id='#{@boss.id}']"
    assert_select "progress#stage-boss-health[value='0']", text: "0/100"
    assert_select ".stage__plate-text", text: "0/100"
    assert_select "#stage-boss-summary", text: "Boss at 0% health, 0 of 100 HP left."
    assert_select ".stage__art", 1
  end

  test "the health bar is named by the boss, and the summary says the HP left and nothing about weeks, days or a schedule" do
    ship_damage(users(:new_user), 10 * HOUR)
    stage

    assert_select "label[for=stage-boss-health]", text: "#{@boss.name}, boss, health"
    assert_select "#stage-boss-summary", text: "Boss at 90% health, 90 of 100 HP left."
    assert_no_match(/weekly|this week|Ends |days left|next boss is on its way/i, css_select(".stage").text)
    assert_select ".stage__next-boss", 0
  end

  test "the stage is wired to the live controller and carries no inline script or style" do
    live("one", seconds: 1800, name: "Ada")
    stage

    assert_select "section.stage[data-controller~='boss-fighters'][data-boss-fighters-url-value=?]", boss_fighters_path
    %w[bar healthText summary plate name arena crowd bossLabel announce].each { |target| assert_select "section.stage [data-boss-fighters-target='#{target}']", 1, target }
    assert_select "section.stage [style]", 0, "no inline styles (CSP)"
    assert_select "section.stage script", 0
    assert_select "section.stage [onclick], section.stage [onmouseover]", 0
  end

  test "the page names players by their chosen name or a handle, and never by a real name, email or Slack id" do
    closed = live("closed", seconds: 3600)
    stage

    [ "Real Name", "private.example.org", closed.hca_uid ].each { |secret| assert_not_includes response.body, secret }
    assert_includes response.body, PublicProfile.handle_for(closed.public_slug)
  end

  def motion_classes = css_select(".stage__crowd > li.stage__fan:not(.stage__fan--you)").to_h { |fan| [ fan["data-fighter-key"], fan["class"].split.grep(/\Astage__fan--(da|db|dc|de|ba|la|lb)\d+\z/).sort ] }

  test "every circle has its own rhythm, and the same person has the same one on every render" do
    10.times { |index| live("walker#{index}", seconds: 1800 + index) }
    live("slugger", seconds: 900).tap { |shipper| ship_damage(shipper, 3600, on: Time.current) }
    stage
    first = motion_classes
    stage
    second = motion_classes

    assert_equal 11, first.size
    assert first.values.all? { |classes| classes.size == Bosses::FighterMotion::STEPS.size }, "a class of each kind"
    assert_equal first, second, "same person, same rhythm"
    assert_equal 11, first.values.uniq.size, "no two circles move alike"
    first.each { |key, classes| assert_equal Bosses::FighterMotion.classes(Bosses::FighterMotion.for_key(key)).sort, classes }
  end

  # Fighter keys come from generated ids, so how many distinct offsets 11 live circles happen to get changes from run to run. The spread is
  # checked on fixed keys instead, straight against the function that hands out the rhythm.
  test "eleven different keys get a spread of start offsets and speeds, and the same key always gets the same ones" do
    keys = (0..10).map { |index| "circle-#{index}" }
    motions = keys.map { |key| Bosses::FighterMotion.for_key(key) }

    assert_equal motions, keys.map { |key| Bosses::FighterMotion.for_key(key) }, "same key, same rhythm"
    assert_operator motions.map { |steps| steps[:da] }.uniq.size, :>, 3, "offsets differ"
    assert_operator motions.map { |steps| steps[:dc] }.uniq.size, :>, 2, "speeds differ"
    assert_equal 11, motions.uniq.size, "no two keys move alike"
  end

  test "the live controller never writes data as HTML, and every stage animation sits behind prefers-reduced-motion" do
    js = Rails.root.join("app/javascript/controllers/boss_fighters_controller.js").read
    assert_no_match(/innerHTML|outerHTML|insertAdjacentHTML|document\.write/, js)
    assert_match(/boss:refresh/, js)
    assert_match(/visibilitychange/, js)
    assert_match(/turbo:before-cache/, Rails.root.join("app/views/dashboard/_stage.html.erb").read)

    css = Rails.root.join("app/assets/stylesheets/dashboard.css").read
    start = css.index("@media (prefers-reduced-motion: no-preference) {")
    depth = 0
    finish = (css.index("{", start)...css.length).find do |index|
      depth += 1 if css[index] == "{"
      depth -= 1 if css[index] == "}"
      depth.zero?
    end
    outside = css[0...start] + css[(finish + 1)..]
    assert_not outside.match?(/\banimation\s*:|\btransition\s*:/), "an animation or transition outside prefers-reduced-motion: no-preference"
    assert_match(/\.stage__fan\s*\{[^}]*transition:[^}]*inline-size[^}]*margin/m, css[start..finish], "size changes animate")
    assert_match(/stage__fan--hit-ship/, css[start..finish])
    assert_match(/\.stage__fan\s*\{[^}]*animation-delay:\s*var\(--delay\)/m, css[start..finish], "each circle starts at its own point")
    assert_no_match(/nth-child\(even\)\s*\{\s*animation-delay/, css, "no shared offset for half the circles")
    assert_no_match(/\bstyle\s*=/, Rails.root.join("app/views/dashboard/_fighter.html.erb").read, "the CSP has no style attributes")
    assert_no_match(/setAttribute\(["']style/, js)
  end
end
