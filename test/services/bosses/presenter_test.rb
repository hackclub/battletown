require "test_helper"
require_relative "../../support/bosses_helper"
require_relative "../../support/ship_images_helper"
require_relative "../../support/fighters_helper"
require_relative "../../support/unshipped_hours_helper"

class Bosses::PresenterTest < ActiveSupport::TestCase
  include BossesHelper
  include ShipImagesHelper
  include FightersHelper
  include UnshippedHoursHelper

  # A Wednesday in week 1 (Friday 13 to Thursday 19 November 2026). The week before it is before the event, so the activity bonus is 0 here.
  WEEK_ONE = Time.utc(2026, 11, 18, 12)
  # Wednesday of week 2: the week before it is week 1, so ships submitted on 14 November feed the multiplier.
  WEEK_TWO = Time.utc(2026, 11, 25, 12)
  X10 = 10_000

  PUBLIC_KEYS = %i[state boss_id boss_name art health_percent damage_percent health_text hp_total hp_left hp_per_hour hp_text summary community_text total shippers fighters preview preview_text preview_tip].freeze
  VIEWER_KEYS = %i[damage_text own_key arena_text].freeze

  setup do
    @user = users(:onboarded)
    @other = users(:new_user)
    @boss = make_boss(name: "Sir Segfault")
  end

  def present(user: @user, now: WEEK_ONE) = Bosses::Presenter.new(user: user, now: now)

  # ---- the empty database ----

  test "with no boss at all the state is none and nothing is claimed" do
    Boss.delete_all
    presenter = present

    assert_equal :none, presenter.state
    assert_not presenter.boss?
    assert_nil presenter.boss_name
    assert_nil presenter.art_path
    assert_nil presenter.art_payload
    assert_nil presenter.hp_text
    assert_nil presenter.health_text
    assert_nil presenter.hp_per_hour
    assert_nil presenter.contributed_text
    assert_nil presenter.spawn_note
    assert_equal "No boss right now.", presenter.summary
    assert_equal [ 0, 0 ], [ presenter.hp_total, presenter.hp_left ]
    assert_equal "Nobody has coded in the last day.", presenter.community_text
  end

  # ---- health, in percent and in HP ----

  test "a fresh boss is at full health with its HP and the rate of a shipped hour" do
    presenter = present

    assert_equal :in_progress, presenter.state
    assert_equal "Sir Segfault", presenter.boss_name
    assert_equal [ 100, 0, "500/500" ], [ presenter.health_percent, presenter.damage_percent, presenter.health_text ]
    assert_equal [ 500, 500, "500 of 500 HP left" ], [ presenter.hp_total, presenter.hp_left, presenter.hp_text ]
    assert_equal "10", presenter.hp_per_hour
    assert_equal "Boss at full health, no hits yet, 500 of 500 HP left.", presenter.summary
  end

  test "ships hit for their hours times their multiplier: 31 hours at x10 is 310 HP, 62% of 500" do
    ship_damage(@other, 31 * HOUR, multiplier_milli: X10)
    presenter = present

    assert_equal [ 62, 38 ], [ presenter.damage_percent, presenter.health_percent ]
    assert_in_delta 0.62, presenter.damage_ratio, 0.0001
    assert_in_delta 0.38, presenter.health_ratio, 0.0001
    assert_equal [ 190, "190 of 500 HP left", "190/500" ], [ presenter.hp_left, presenter.hp_text, presenter.health_text ]
    assert_equal 190 * HOUR, presenter.remaining_seconds
    assert_equal "Boss at 38% health, 190 of 500 HP left.", presenter.summary
  end

  test "ships stamped with different multipliers add up each at their own rate" do
    ship_damage(@other, 10 * HOUR, multiplier_milli: X10) # 100 HP
    ship_damage(@other, 10 * HOUR, multiplier_milli: 1_500) # 15 HP
    assert_equal 115, 500 - present.hp_left
  end

  test "the health text is the HP left over the total in every state: 500/500, then the real number once a whole HP has landed" do
    assert_equal "500/500", present.health_text
    ship_damage(@other, 36) # 0.01 HP: under one HP still reads untouched, in the boss's favour
    assert_equal [ "500/500", 100, 500 ], [ present.health_text, present.health_percent, present.hp_left ]
    ship_damage(@other, 4 * HOUR) # 4.01 HP of damage: 4 whole HP, still under 1% of the bar
    assert_equal [ "496/500", 100 ], [ present.health_text, present.health_percent ]
    ship_damage(@other, 3 * HOUR, multiplier_milli: X10) # 30 more HP: 6% of the bar
    assert_equal [ "466/500", 94, 466 ], [ present.health_text, present.health_percent, present.hp_left ]
  end

  test "a hit of less than one HP leaves the plate at the full total" do
    ship_damage(@other, 3_599)
    assert_equal "500/500", present.health_text
    ship_damage(@other, 1)
    assert_equal "499/500", present.health_text
  end

  test "a boss with 5000 HP reads 5000/5000 with no thousands separator" do
    Boss.delete_all
    make_boss(name: "Big One", hp: 5_000)
    assert_equal "5000/5000", present.health_text
    ship_damage(@other, 1_234 * HOUR, multiplier_milli: 1_000) # 1234 HP at 1 HP an hour
    assert_equal "3766/5000", present.health_text
  end

  test "HP left is rounded in the boss's favour: damage counts in whole HP, rounded down" do
    ship_damage(@other, 3_599)
    assert_equal 500, present.hp_left, "less than one HP of damage"
    ship_damage(@other, 1)
    assert_equal 499, present.hp_left
    ship_damage(@other, 3_599)
    assert_equal 499, present.hp_left, "1.99 HP of damage is one HP"
    ship_damage(@other, 1)
    assert_equal 498, present.hp_left
  end

  test "one HP-second short of the health is 99% damage; the last second reads 0 HP left and 0/500" do
    ship_damage(@other, (500 * HOUR) - 1)
    presenter = present
    assert_equal [ 1, 1, "1/500" ], [ presenter.health_percent, presenter.hp_left, presenter.health_text ]
    assert_equal :in_progress, presenter.state

    ship_damage(@other, 1)
    presenter = present
    assert_equal [ 0, 0, "0/500", "0 of 500 HP left" ], [ presenter.health_percent, presenter.hp_left, presenter.health_text, presenter.hp_text ]
  end

  test "a boss that took more than its health and has not been recorded yet still reads 0, never negative, and stays the live boss" do
    ship_damage(@other, 600 * HOUR)
    presenter = present

    assert_equal :in_progress, presenter.state
    assert_equal [ 100, 0, 0, "0/500" ], [ presenter.damage_percent, presenter.health_percent, presenter.hp_left, presenter.health_text ]
    assert_equal 0, presenter.remaining_seconds
    assert_equal "Boss at 0% health, 0 of 500 HP left.", presenter.summary
  end

  test "coding that is not shipped is not a hit, and neither is a draft, a withdrawn or a rejected ship" do
    add_hours(@user, Date.new(2026, 11, 18), 5 * HOUR)
    ship_damage(@user, 5_000, status: "draft")
    ship_damage(@user, 5_000, status: "withdrawn")
    ship_damage(@user, 5_000, status: "rejected")
    presenter = present

    assert_equal [ 0, "500/500", 500 ], [ presenter.contributed_seconds, presenter.health_text, presenter.hp_left ]
    assert_equal "Ship a project to land your first hit.", presenter.contributed_text
  end

  test "an approved ship counts at its approved seconds" do
    ship_damage(@user, 2 * HOUR, status: "approved", approved_seconds: HOUR, multiplier_milli: X10)
    ship_damage(@other, 3 * HOUR, multiplier_milli: X10)
    presenter = present

    assert_equal 10, presenter.contributed_hp
    assert_equal 40, 500 - presenter.hp_left
  end

  test "only the ships on this boss count: a ship on the boss before it does not" do
    @boss.update!(ended_at: Time.utc(2026, 11, 15), defeated_at: Time.utc(2026, 11, 15)) # the first boss falls...
    ship_damage(@user, 20 * HOUR, on: Time.utc(2026, 11, 14, 12), boss: @boss)
    successor = make_boss(name: "Mr. Tabs-Not-Spaces", spawned_at: Time.utc(2026, 11, 15)) # ...and the next one is live
    ship_damage(@user, HOUR, on: Time.utc(2026, 11, 16, 12), multiplier_milli: X10)

    presenter = present
    assert_equal [ successor.id, 10, 490 ], [ presenter.boss_id, presenter.contributed_hp, presenter.hp_left ]
  end

  test "the stage is about the live boss whatever day it is: nothing is picked by date" do
    assert_equal "Sir Segfault", present(now: Time.utc(2026, 11, 14)).boss_name
    assert_equal "Sir Segfault", present(now: Time.utc(2027, 3, 1)).boss_name
  end

  # ---- the rate ----

  test "the rate is the boss's base rate, written without trailing zeros" do
    {
      10_000 => "10", 13_500 => "13.5", 3_666 => "3.666", 500 => "0.5", 100 => "0.1", 1_001 => "1.001", 1_000_000 => "1000", 12_050 => "12.05"
    }.each { |milli, text| assert_equal text, Bosses::Presenter.rate_text(milli), milli.to_s }
  end

  test "a boss with a fractional base shows it" do
    @boss.update!(hp_per_hour_milli: 3_333)
    assert_equal "3.333", present.hp_per_hour
  end

  test "last week's hours raise the rate in force: 200 hours shipped last week is +40% on a base of 10" do
    ship_damage(@other, 200 * HOUR, on: Time.utc(2026, 11, 14, 12))
    assert_equal "10", present(now: WEEK_ONE).hp_per_hour, "week 1 has no week before it"
    assert_equal "14", present(now: WEEK_TWO).hp_per_hour
  end

  test "the rate is the one the boss was spawned with, not the current next-boss setting" do
    BossSetting.current.update!(next_hp_per_hour_milli: 40_000)
    assert_equal "10", present.hp_per_hour
  end

  # ---- the viewer's own contribution ----

  test "own contribution is the current user's alone, in whole HP rounded down" do
    ship_damage(@user, 90 * 60, multiplier_milli: X10) # 15 HP
    ship_damage(@user, 5 * 60, multiplier_milli: X10) # 0.83 HP
    ship_damage(@other, 40 * HOUR, multiplier_milli: X10)

    assert_equal 15, present.contributed_hp
    assert_equal "You've dealt 15 HP.", present.contributed_text
    assert_equal 400, present(user: @other).contributed_hp
  end

  test "a hit worth less than one HP says so, and nothing yet invites the first hit" do
    assert_equal "Ship a project to land your first hit.", present.contributed_text
    ship_damage(@user, 5 * 60)
    assert_equal "You've dealt less than 1 HP.", present.contributed_text
  end

  test "nothing about anyone else's total or name is in the texts" do
    @other.update!(display_name: "Zebulon Quasar")
    ship_damage(@other, 40 * HOUR, multiplier_milli: X10)
    texts = [ present.summary, present.health_text, present.hp_text, present.community_text, present.contributed_text, present.arena_text ].join(" ")

    assert_not_includes texts, "Zebulon"
    assert_not_includes texts, "400 HP", "another person's own total is never shown"
    assert_equal 0, present.contributed_seconds
  end

  # ---- the picture ----

  test "a boss without a library picture shows the built-in cut-out with its alt text" do
    presenter = present
    assert_equal [ "design/boss-weekly.webp", 1000, 965 ], presenter.stage_art
    assert_equal "bosses/placeholder.webp", presenter.art_path
    assert_equal Boss::ARTS.fetch("placeholder"), presenter.art_alt
    art = presenter.art_payload
    assert_match %r{\A/assets/design/boss-weekly-[0-9a-f]+\.webp\z}, art[:url]
    assert_equal [ true, 1000, 965, Boss::ARTS.fetch("placeholder") ], art.values_at(:cutout, :width, :height, :alt)
  end

  test "a boss with a library picture shows it, at its own size and with the staff's alt text, served by id and version" do
    image = make_boss_image(alt: "A boss with a very big hat", width: 64, height: 32)
    @boss.update!(boss_image: image)
    presenter = present

    assert_match(%r{\A/bosses/#{@boss.id}/art\?v=\h{12}\z}, presenter.art_path)
    assert_equal [ presenter.art_path, 64, 32 ], presenter.stage_art
    assert_equal "A boss with a very big hat", presenter.art_alt
    assert_equal [ presenter.art_path, 64, 32, "A boss with a very big hat", false ], presenter.art_payload.values_at(:url, :width, :height, :alt, :cutout)
  end

  test "a picture uploaded without alt text still has a description for screen readers" do
    @boss.update!(boss_image: make_boss_image(alt: nil))
    assert_equal BossImage::DEFAULT_ALT, present.art_alt
  end

  test "the presenter never reads the picture bytes: the library row is loaded column by column, without content" do
    @boss.update!(boss_image: make_boss_image)
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] if payload[:sql].match?(/\ASELECT.*FROM "boss_images"/m) }
    Bosses::Presenter.new(user: @user, now: WEEK_ONE).public_payload
    ActiveSupport::Notifications.unsubscribe(subscriber)

    assert_not_empty statements, "the picture's row was read (for its version and size)"
    statements.each do |sql|
      assert_no_match(/"boss_images"\.\*|"content"/, sql)
      assert_match(/"sha256"/, sql)
    end
  end

  # ---- the boss that took over ----

  test "a boss that took over after a defeat carries a note for the next 24 hours naming both" do
    fallen_at = Time.utc(2026, 11, 18, 10)
    @boss.update!(ended_at: fallen_at, defeated_at: fallen_at)
    make_boss(name: "Gary the Garbage Collector", spawned_at: fallen_at)

    assert_equal "Sir Segfault was defeated. Gary the Garbage Collector has appeared.", present(now: fallen_at + 1.hour).spawn_note
    assert_nil present(now: fallen_at + 25.hours).spawn_note
  end

  test "a boss that took over from one that ended without a defeat does not claim a defeat" do
    handed_over = Time.utc(2026, 11, 18, 10)
    @boss.update!(ended_at: handed_over) # the chain's first boss replaced a boss from before the chain
    make_boss(name: "Lady Latency", spawned_at: handed_over)

    assert_equal "Lady Latency has appeared.", present(now: handed_over + 1.hour).spawn_note
  end

  test "the first boss of a new chain announces itself, and an old boss has no note" do
    assert_equal "Sir Segfault has appeared.", present(now: @boss.spawned_at + 1.hour).spawn_note
    assert_nil present(now: @boss.spawned_at + 3.days).spawn_note
  end

  test "a recorded defeat puts the successor on the stage at full health, never the fallen boss" do
    ship_damage(@other, 600 * HOUR)
    assert Bosses::CheckDefeat.call(@boss)
    successor = Boss.live.first
    presenter = present(now: Time.current)

    assert_equal [ successor.id, :in_progress, 100, "#{successor.hp}/#{successor.hp}" ], [ presenter.boss_id, presenter.state, presenter.health_percent, presenter.health_text ]
    assert_equal [ 0, 0 ], [ presenter.damage_percent, presenter.contributed_seconds ], "no overflow from the boss before it"
    assert_equal "#{@boss.name} was defeated. #{successor.name} has appeared.", presenter.spawn_note
  end

  # ---- the people around the boss ----

  test "the community counts people with 15 minutes in the last 24 hours (not the UTC date), and only counts" do
    fighter("one", seconds: 900)
    fighter("short", seconds: 899)
    fighter("early", seconds: 3600, ago: 30.hours)
    assert_equal 1, present(now: NOW).fighter_count
    assert_equal "1 person coded in the last day.", present(now: NOW).community_text

    fighter("two", seconds: 3600)
    presenter = present(now: NOW)
    assert_equal 2, presenter.fighter_count
    assert_equal "2 people coded in the last day.", presenter.community_text
    assert_not presenter.quiet?
  end

  test "the community text says how many of them shipped, and nothing about shipping when none did" do
    shipper = fighter("shipper", seconds: 1800)
    fighter("other", seconds: 1800)
    assert_equal "2 people coded in the last day.", present(now: NOW).community_text

    ship_damage(shipper, 3600, on: NOW - 2.hours)
    presenter = present(now: NOW)
    assert_equal 1, presenter.shipper_count
    assert_equal "2 people coded in the last day. 1 of them shipped.", presenter.community_text
    assert_equal "2 people coded in the last day. 1 of them shipped. Ship a project to land your first hit.", presenter.arena_text, "the viewer shipped nothing themselves"
  end

  test "nobody coded: a quiet line, and the arena sentence leaves the headcount to it" do
    presenter = present(now: NOW)
    assert_predicate presenter, :quiet?
    assert_equal "Nobody has coded in the last day. Be the first to hit it.", presenter.community_text
    assert_equal "Nobody has coded in the last day. Be the first to hit it. Ship a project to land your first hit.", presenter.arena_text, "the empty arena is said in words, never drawn"
  end

  test "the circles are the fighters, with the viewer's own marked" do
    fighter("other", seconds: 1800, name: "Ada")
    code_ago(@user, 3600)
    presenter = present(now: NOW)

    assert_equal 2, presenter.fighters.size
    assert_equal [ true ], presenter.fighters.select(&:you).map(&:you)
    assert_equal "Ada", presenter.fighters.find { |circle| !circle.you }.name
    assert_equal Bosses::Fighters.key_for(@user.id, @boss), presenter.fighters.find(&:you).key
    assert_equal presenter.fighters.find(&:you).key, presenter.own_key
  end

  test "people who coded are counted, but coding does not hurt the boss" do
    fighter("coder", seconds: 900)
    presenter = present(now: NOW)
    assert_equal 1, presenter.fighter_count
    assert_equal [ "500/500", 0 ], [ presenter.health_text, presenter.damage_percent ]
  end

  # ---- the payloads ----

  test "the public payload is exactly these keys: no stray key, no name, nothing per person" do
    payload = present(user: nil).public_payload
    assert_equal PUBLIC_KEYS.sort, payload.keys.sort
    assert_not_includes payload.keys, :next_boss_text
    assert_not_includes payload.keys, :ends_text
  end

  test "the live payload is the public one plus only the viewer's own parts" do
    live = present.live_payload
    assert_equal (PUBLIC_KEYS + VIEWER_KEYS).sort, live.keys.sort
    assert_equal present(user: nil).public_payload, live.except(*VIEWER_KEYS)
    assert_equal [ "Ship a project to land your first hit.", Bosses::Fighters.key_for(@user.id, @boss) ], live.values_at(:damage_text, :own_key)
  end

  test "the payload carries the HP numbers of the boss and the rate as a display string" do
    ship_damage(@other, 31 * HOUR, multiplier_milli: X10)
    payload = present(user: nil).public_payload

    assert_equal [ :in_progress, @boss.id, "Sir Segfault", 38, 62, "190/500" ], payload.values_at(:state, :boss_id, :boss_name, :health_percent, :damage_percent, :health_text)
    assert_equal [ 500, 190, "10", "190 of 500 HP left" ], payload.values_at(:hp_total, :hp_left, :hp_per_hour, :hp_text)
    assert_kind_of String, payload[:hp_per_hour]
  end

  test "the HP text of a boss with nothing left" do
    ship_damage(@other, 500 * HOUR)
    assert_equal "0 of 500 HP left", present(user: nil).public_payload[:hp_text]
  end

  # ---- the lighter segment ----

  test "with three projects holding unshipped hours the payload has the segment and the sentence, and no number about a person" do
    unshipped_projects(3) # 6 hours at 10 HP an hour: 60 HP, 12% of a 500 HP boss
    presenter = present(user: nil)
    payload = presenter.public_payload

    assert_equal({ percent: 12, hp: 60, would_defeat: false }, payload[:preview])
    assert_equal "If everyone shipped the hours they have coded so far, the boss would lose about 60 more HP, 12% of its health.", payload[:preview_text]
    assert_equal "Boss at full health, no hits yet, 500 of 500 HP left.", payload[:summary], "the summary itself is unchanged"
    assert_equal "60 HP coded, not shipped yet", payload[:preview_tip], "the card's one short line"
    assert_equal "#{payload[:summary]} #{payload[:preview_text]}", presenter.stage_summary
    text = payload.to_json
    assert_no_match(/"projects"|"seconds"|"count"/, JSON.generate(payload[:preview]))
    User.pluck(:email, :display_name, :hca_uid, :slack_id).flatten.compact.each { |word| assert_not_includes text, word }
  end

  test "the segment starts where the damage ends and never runs past the bar" do
    unshipped_projects(3, seconds: 3 * HOUR) # 9 hours: 90 HP
    ship_damage(@other, 37 * HOUR, multiplier_milli: X10) # 370 HP dealt: 74% damage, 26% left
    payload = present(user: nil).public_payload

    assert_equal [ 74, 26 ], payload.values_at(:damage_percent, :health_percent)
    assert_equal 18, payload[:preview][:percent]
    assert_operator payload[:preview][:percent], :<=, payload[:health_percent]
  end

  test "when everyone's hours would be enough the segment fills what is left and the sentence says so" do
    unshipped_projects(3, seconds: 20 * HOUR)
    ship_damage(@other, 30 * HOUR, multiplier_milli: X10)
    presenter = present(user: nil)

    assert_equal({ percent: 40, hp: 200, would_defeat: true }, presenter.preview)
    assert_equal "Everyone's unshipped hours together would be enough to defeat the boss.", presenter.preview_text
    assert_equal "Enough coded to defeat the boss, not shipped yet", presenter.preview_tip
    assert_equal 100, presenter.damage_percent + presenter.preview[:percent]
  end

  test "a segment under one percent is described in words, not as 0%" do
    @boss.update!(hp: 5_000, hp_per_hour_milli: 10_000)
    unshipped_projects(3, seconds: 1 * HOUR) # 30 HP of 5000 HP: 0.6%
    presenter = present(user: nil)

    assert_equal 0, presenter.preview[:percent]
    assert_equal "If everyone shipped the hours they have coded so far, the boss would lose about 30 more HP, less than 1% of its health.", presenter.preview_text
    assert_equal "30 HP coded, not shipped yet", presenter.preview_tip
  end

  test "one player's unshipped hours are enough for the segment (there is no minimum number of players), and the payload names nobody" do
    unshipped_project("solo", seconds: 3 * HOUR) # 3 hours at 10 HP an hour: 30 HP, 6% of a 500 HP boss
    presenter = present(user: nil)
    payload = presenter.public_payload

    assert_equal({ percent: 6, hp: 30, would_defeat: false }, payload[:preview])
    assert_equal "If everyone shipped the hours they have coded so far, the boss would lose about 30 more HP, 6% of its health.", payload[:preview_text]
    text = payload.to_json
    User.pluck(:email, :display_name, :hca_uid, :slack_id, :public_slug).flatten.compact.each { |word| assert_not_includes text, word }
    assert_equal %i[hp percent would_defeat], payload[:preview].keys.sort, "an aggregate: no player, project or count"
  end

  test "with no unshipped hours nothing is shown and the summary is just the summary" do
    unshipped_project("tiny", seconds: 600) # under the minimum a ship needs: ignored
    presenter = present(user: nil)
    payload = presenter.public_payload

    assert_nil payload[:preview]
    assert_nil payload[:preview_text]
    assert_nil payload[:preview_tip]
    assert_equal presenter.summary, presenter.stage_summary
    assert payload.key?(:preview), "the key is always there, null when there is nothing"
  end

  test "the segment uses the rate the stage shows, activity bonus included" do
    unshipped_projects(3) # 6 hours
    ship_damage(@other, 100 * HOUR, on: Time.utc(2026, 11, 14, 12), multiplier_milli: 1000) # 100 shipped hours in week 1: +20% in week 2
    presenter = present(user: nil, now: WEEK_TWO)

    assert_equal "12", presenter.hp_per_hour
    assert_equal 72, presenter.preview[:hp]
  end

  test "without a boss there is no segment" do
    Boss.delete_all
    presenter = present(user: nil)
    assert_nil presenter.preview
    assert_nil presenter.preview_text
    assert_nil presenter.preview_tip
    assert_nil presenter.public_payload[:preview]
  end

  test "the same segment is in the payload for every viewer" do
    unshipped_projects(3)
    assert_equal present(user: nil).public_payload.slice(:preview, :preview_text, :preview_tip), present.live_payload.slice(:preview, :preview_text, :preview_tip)
  end

  test "the payload of an empty database is still well formed" do
    Boss.delete_all
    payload = present(user: nil).public_payload
    assert_equal PUBLIC_KEYS.sort, payload.keys.sort
    assert_equal [ :none, nil, nil, nil ], payload.values_at(:state, :boss_id, :art, :hp_text)
  end

  test "the live payload carries the public bits, and nothing that names anyone" do
    ada = fighter("ada", seconds: 7200, name: "Ada")
    ship_damage(ada, 3600, on: NOW - 2.hours)
    closed = fighter("closed", seconds: 1800)
    payload = present(now: NOW).live_payload

    assert_equal [ :in_progress, "Sir Segfault", 2, 1 ], [ payload[:state], payload[:boss_name], payload[:total], payload[:shippers] ]
    assert_equal %i[key name title initial tone size tier path avatar_url you label detail status hint motion].sort, payload[:fighters].first.keys.sort
    named, other = payload[:fighters]
    assert_equal [ "Ada", "Ada", "A", "ship", "https://hackclub.enterprise.slack.com/team/#{ada.slack_id}", 4 ], named.values_at(:name, :title, :initial, :tier, :path, :size)
    handle = PublicProfile.handle_for(closed.public_slug)
    assert_equal [ handle, handle.first, "https://hackclub.enterprise.slack.com/team/#{closed.slack_id}" ], other.values_at(:name, :initial, :path), "everybody has a name and a link"
    text = payload.to_json
    [ "private.example.org", "Real Name", "ident!", "\"#{ada.id}\"", ada.email, ada.hca_uid ].each { |secret| assert_not_includes text, secret }
    assert_not_includes text, "\"#{ada.public_slug}\"", "the profile address is not in the payload at all"
  end

  test "a push has nobody marked you, while the viewer's own answer has them" do
    code_ago(@user, 3600)
    assert(present(user: @user, now: NOW).live_payload[:fighters].one? { |circle| circle[:you] })
    assert_not(present(user: nil, now: NOW).public_payload[:fighters].any? { |circle| circle[:you] })
  end

  test "a bounded number of queries however many people coded" do
    present(now: NOW).live_payload
    baseline = count_queries { present(now: NOW).live_payload }
    Rails.cache.clear
    20.times { |index| fighter("many#{index}", seconds: 1800 + index) }
    more = count_queries { present(now: NOW).live_payload }
    assert_operator more, :<=, baseline + 2, "baseline #{baseline}, with 20 people #{more}"
  end

  def count_queries
    count = 0
    counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE)/i) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end
end
