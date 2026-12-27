require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/bosses_helper"

class ShipTest < ActiveSupport::TestCase
  include ShipsTestSupport
  include BossesHelper

  setup do
    @user = users(:onboarded)
    @project = make_project(@user)
    @other_user = users(:new_user)
  end

  def build_ship(**attrs)
    Ship.new({ user: @user, project: @project, status: "submitted", description: "Cows", repo_url: REPO, coded_seconds: 3600,
               window_start_date: Date.new(2026, 11, 9), window_end_date: Date.new(2026, 11, 9), daily_seconds: { "2026-11-09" => 3600 },
               submitted_at: Time.current }.merge(attrs))
  end

  test "window_taken? is the window_taken scope's rule for a ship in hand: submitted, approved and rejected ships, and any ship whose hours are spent" do
    taken = %w[submitted approved rejected]
    Ship::STATUSES.each do |status|
      assert_equal taken.include?(status), Ship.new(status: status, hours_spent: false).window_taken?, status
      assert Ship.new(status: status, hours_spent: true).window_taken?, "#{status} with its hours spent"
    end
  end

  test "boss_counted_overlapping finds the changes-needed ships that kept their place in a kill, by Hackatime name or by project for a legacy ship" do
    other = make_project(@user, name: "Other", hackatime: nil)
    named = build_ship(status: "changes_needed", rejection_reason: "Fix it.", reviewed_at: Time.current, boss_counted: true, hackatime_projects: [ "space-farm" ], project: @project)
    named.save!(validate: false)
    legacy = build_ship(status: "changes_needed", rejection_reason: "Fix it.", reviewed_at: Time.current, boss_counted: true, hackatime_projects: [], project: other)
    legacy.save!(validate: false)
    build_ship(status: "changes_needed", rejection_reason: "Fix it.", reviewed_at: Time.current, boss_counted: false, hackatime_projects: [ "uncounted" ]).save!(validate: false)
    rows = ->(project, names) { Ship.boss_counted_overlapping(user_id: @user.id, project_id: project.id, names: names, extra: [ :coded_seconds ]) }
    assert_equal [ [ @project.id, [ "space-farm" ], 3600 ] ], rows.call(@project, [ "space-farm", "other" ])
    assert_empty rows.call(@project, [ "elsewhere" ])
    assert_equal [ other.id ], rows.call(other, []).map(&:first), "a legacy ship with no names matches by project"
    assert_empty Ship.boss_counted_overlapping(user_id: @other_user.id, project_id: @project.id, names: [ "space-farm" ])
  end

  test "a complete ship is valid and keeps its snapshot" do
    ship = build_ship
    assert ship.valid?, ship.errors.full_messages.to_sentence
    ship.save!
    assert_equal({ Date.new(2026, 11, 9) => 3600 }, ship.daily_seconds_by_date)
    assert_equal [ Date.new(2026, 11, 9) ], ship.window_dates
  end

  test "the description is required to submit (1 to 1000 characters) but not for a draft" do
    assert_not build_ship(description: "  ").valid?
    assert_not build_ship(description: "x" * 1001).valid?
    assert build_ship(description: "x" * 1000).valid?
    assert build_ship(status: "draft", description: nil, submitted_at: nil, repo_url: nil).valid?
  end

  test "the git link is required to submit, must be a repository link over https on any git host, and is tidied" do
    assert_not build_ship(repo_url: nil).valid?
    [ "http://github.com/a/b", "https://gitlab.com/a", "http://gitlab.com/a/b", "https://github.com/a", "https://github.com/a/b/tree/main", "javascript:alert(1)", "https://github.com/#{'a' * 40}/x" ].each do |bad|
      assert_not build_ship(repo_url: bad).valid?, bad
    end
    ship = build_ship(repo_url: "https://www.GitHub.com/Octo/Space-Farm.git/")
    assert ship.valid?
    assert_equal REPO, ship.repo_url
    gitlab = build_ship(repo_url: "HTTPS://GitLab.com/Octo/Space-Farm.git/")
    assert gitlab.valid?
    assert_equal "https://gitlab.com/Octo/Space-Farm", gitlab.repo_url
    gitlab.save!
  end

  test "the demo link is optional, https only and at most 300 characters" do
    assert build_ship(demo_url: nil).valid?
    assert build_ship(demo_url: "https://play.example.com/game").valid?
    [ "http://example.com", "ftp://example.com", "https://", "https://user:pw@example.com", "https://exa mple.com", "javascript:alert(1)", "https://example.com/#{'a' * 300}" ].each do |bad|
      assert_not build_ship(demo_url: bad).valid?, bad
    end
  end

  test "coded time and the window must be consistent" do
    assert_not build_ship(coded_seconds: 0, daily_seconds: {}).valid?
    assert_not build_ship(window_end_date: Date.new(2026, 11, 8)).valid?
    assert_not build_ship(daily_seconds: { "2026-11-09" => 1800 }).valid?, "the per-day seconds must add up to the coded time"
    assert_not build_ship(daily_seconds: { "2026-11-09" => 4200, "2026-11-10" => -600 }).valid?
  end

  test "approved seconds exist only on an approved ship, are above zero and never above the coded time" do
    approved = build_ship(status: "approved", approved_seconds: 1800, reviewed_at: Time.current)
    assert approved.valid?
    assert approved.tap { |ship| ship.approved_seconds = 3600 }.valid?
    assert_not approved.tap { |ship| ship.approved_seconds = 3601 }.valid?
    assert_not approved.tap { |ship| ship.approved_seconds = 0 }.valid?
    assert_not approved.tap { |ship| ship.approved_seconds = nil }.valid?
    assert_not build_ship(approved_seconds: 600).valid?, "a submitted ship has no approved hours"
  end

  test "a rejected ship needs a reason, up to 1000 characters, and nothing else has one" do
    assert_not build_ship(status: "rejected", reviewed_at: Time.current).valid?
    assert_not build_ship(status: "rejected", reviewed_at: Time.current, rejection_reason: "x" * 1001).valid?
    assert build_ship(status: "rejected", reviewed_at: Time.current, rejection_reason: "x" * 1000).valid?
    assert_not build_ship(rejection_reason: "no").valid?
  end

  test "the project must belong to the user" do
    ship = build_ship(user: @other_user)
    assert_not ship.valid?
    assert_includes ship.errors.full_messages.to_sentence, "must be one of your projects"
  end

  test "a project holds one draft, and any number of waiting ships, in the model and in the database" do
    build_ship.save!
    draft = build_ship(status: "draft", submitted_at: nil, repo_url: nil)
    assert draft.valid?, "a waiting ship and a draft can stand together"
    draft.save!
    assert build_ship.valid?, "a second and third waiting ship are allowed"
    assert_not build_ship(status: "draft", submitted_at: nil, repo_url: nil).valid?, "and so is a second draft"
    assert_raises(ActiveRecord::RecordNotUnique) { insert_ship_sql!(raw_ship_values(@user, @project).merge(status: "draft", submitted_at: nil)) }
    assert build_ship(status: "withdrawn").valid?, "finished ships do not count as open"
  end

  test "the snapshot cannot change after submission" do
    ship = build_ship.tap(&:save!)
    assert_not ship.update(coded_seconds: 7200, daily_seconds: { "2026-11-09" => 7200 })
    assert ship.errors.full_messages.to_sentence.include?("cannot change")
    draft = build_ship(status: "draft", submitted_at: nil).tap { |s| s.project = make_project(@user, name: "Other", hackatime: "other") }
    draft.save!
    assert draft.update(coded_seconds: 7200, daily_seconds: { "2026-11-09" => 7200 }, window_end_date: Date.new(2026, 11, 9))
  end

  test "the database refuses what the model refuses, even with raw SQL" do
    bad = {
      "unknown status" => { status: "lost" },
      "submitted without a description" => { description: "  " },
      "description over 1000" => { description: "x" * 1001 },
      "submitted without a repo" => { repo_url: nil },
      "repo link with no repository in it" => { repo_url: "https://example.com/a" },
      "github deep link" => { repo_url: "https://github.com/a/b/tree/main" },
      "repo over http" => { repo_url: "http://github.com/a/b" },
      "demo over http" => { demo_url: "http://example.com" },
      "demo with a space" => { demo_url: "https://exa mple.com" },
      "no coded seconds" => { coded_seconds: 0 },
      "window ends before it starts" => { window_end_date: "2026-11-01" },
      "approved seconds on a submitted ship" => { approved_seconds: 100 },
      "approved without seconds" => { status: "approved", reviewed_at: "2026-11-10 13:00:00" },
      "approved seconds above coded" => { status: "approved", approved_seconds: 3601, reviewed_at: "2026-11-10 13:00:00" },
      "approved zero seconds" => { status: "approved", approved_seconds: 0, reviewed_at: "2026-11-10 13:00:00" },
      "approved without a review time" => { status: "approved", approved_seconds: 100 },
      "rejected without a reason" => { status: "rejected", reviewed_at: "2026-11-10 13:00:00" },
      "reason on a submitted ship" => { rejection_reason: "no" },
      "reason over 1000" => { status: "rejected", rejection_reason: "x" * 1001, reviewed_at: "2026-11-10 13:00:00" },
      "submitted without a submission time" => { submitted_at: nil },
      "payout note on a submitted ship" => { payout_note: "n" },
      "daily seconds not an object" => { daily_seconds: "[1]" }
    }
    bad.each do |label, overrides|
      assert_raises(ActiveRecord::StatementInvalid, ActiveRecord::RecordNotUnique, label) do
        ActiveRecord::Base.transaction(requires_new: true) { insert_ship_sql!(raw_ship_values(@user, @project, **overrides)) }
      end
    end
    assert_equal 0, Ship.count
    assert_nothing_raised { ActiveRecord::Base.transaction(requires_new: true) { insert_ship_sql!(raw_ship_values(@user, @project)) } }
  end

  test "the database refuses a ship whose project belongs to someone else" do
    assert_raises(ActiveRecord::InvalidForeignKey) do
      ActiveRecord::Base.transaction(requires_new: true) { insert_ship_sql!(raw_ship_values(@other_user, @project)) }
    end
  end

  test "deleting the user deletes their ships, and the reviewer link is only cleared when a reviewer is deleted" do
    reviewer = User.create!(hca_uid: "ident!reviewer-#{SecureRandom.hex(4)}", display_name: "Reviewer")
    ship = build_ship(status: "approved", approved_seconds: 3600, reviewed_at: Time.current, reviewer: reviewer).tap(&:save!)

    reviewer.delete
    assert_nil ship.reload.reviewer_id
    assert_equal "approved", ship.status

    @user.delete
    assert_not Ship.exists?(ship.id)
  end

  test "deleting a project deletes its ships" do
    ship = build_ship.tap(&:save!)
    @project.destroy
    assert_not Ship.exists?(ship.id)
  end

  test "a project with a waiting or approved ship is not deletable, a rejected or withdrawn one is" do
    ship = build_ship.tap(&:save!)
    assert_not @project.deletable?
    ship.update!(status: "withdrawn")
    assert @project.deletable?
  end

  test "review order lists waiting ships oldest first, then the rest newest first" do
    other = make_project(@user, name: "B", hackatime: "b")
    third = make_project(@user, name: "C", hackatime: "c")
    done = build_ship(status: "approved", approved_seconds: 100, reviewed_at: Time.current, submitted_at: 5.days.ago).tap(&:save!)
    newer = Ship.create!(user: @user, project: other, status: "submitted", description: "d", repo_url: REPO, coded_seconds: 3600,
                         window_start_date: Date.new(2026, 11, 9), window_end_date: Date.new(2026, 11, 9), daily_seconds: { "2026-11-09" => 3600 }, submitted_at: 1.day.ago)
    older = Ship.create!(user: @user, project: third, status: "submitted", description: "d", repo_url: REPO, coded_seconds: 3600,
                         window_start_date: Date.new(2026, 11, 9), window_end_date: Date.new(2026, 11, 9), daily_seconds: { "2026-11-09" => 3600 }, submitted_at: 3.days.ago)
    assert_equal [ older, newer, done ], Ship.review_order.to_a
  end

  # --- the boss and the damage multiplier (the boss chain) -------------------------------------------------------------------------

  def draft_ship = build_ship(status: "draft", submitted_at: nil).tap(&:save!)

  test "a ship has no boss and the multiplier x1 until it is submitted" do
    draft = draft_ship
    assert_nil draft.boss_id
    assert_equal 1000, draft.damage_multiplier_milli
  end

  test "a draft takes its boss and multiplier on the way to submitted" do
    boss = make_boss
    draft = draft_ship
    draft.assign_attributes(status: "submitted", submitted_at: Time.current, boss_id: boss.id, damage_multiplier_milli: 11_000)
    assert draft.save, draft.errors.full_messages.to_sentence
    assert_equal [ boss, 11_000 ], [ draft.reload.boss, draft.damage_multiplier_milli ]
  end

  test "a draft cannot be submitted without a boss" do
    draft = draft_ship
    draft.assign_attributes(status: "submitted", submitted_at: Time.current)
    assert_not draft.save
    assert_includes draft.errors[:boss], "must be set when a ship is submitted"
    assert_equal "draft", draft.reload.status
  end

  test "a caller that sends a ship for review can insist on a boss, even for a new row" do
    ship = build_ship(boss_required: true)
    assert_not ship.valid?
    assert_includes ship.errors[:boss], "must be set when a ship is submitted"
    ship.boss_id = make_boss.id
    assert ship.valid?
    assert build_ship.valid?, "without the flag a directly built ship (old data, tests) needs no boss"
  end

  test "the boss and the multiplier are frozen once the ship is submitted" do
    boss = make_boss(ended_at: Time.current)
    other = make_boss
    ship = build_ship(boss_id: boss.id, damage_multiplier_milli: 11_000).tap(&:save!)

    ship.boss_id = other.id
    assert_not ship.valid?
    assert_includes ship.errors[:base], "A submitted ship's hours, boss and tutorial answer cannot change"
    ship.reload.damage_multiplier_milli = 1000
    assert_not ship.valid?
    ship.reload.boss_id = nil
    assert_not ship.valid?
    assert_equal [ boss.id, 11_000 ], ship.reload.then { |saved| [ saved.boss_id, saved.damage_multiplier_milli ] }
  end

  test "a ship from before the chain has no boss and can still be approved, rejected or withdrawn" do
    legacy = build_ship.tap(&:save!)
    assert_nil legacy.boss_id
    assert legacy.update(status: "approved", approved_seconds: 1800, reviewed_at: Time.current), legacy.errors.full_messages.to_sentence
    assert_equal 1000, legacy.reload.damage_multiplier_milli

    other = Ship.create!(user: @user, project: make_project(@user, name: "B", hackatime: "b"), status: "submitted", description: "d", repo_url: REPO, coded_seconds: 3600,
                         window_start_date: Date.new(2026, 11, 9), window_end_date: Date.new(2026, 11, 9), daily_seconds: { "2026-11-09" => 3600 }, submitted_at: Time.current)
    assert other.update(status: "rejected", rejection_reason: "Not yet", reviewed_at: Time.current)
  end

  test "a withdrawn or rejected ship keeps its boss for history" do
    boss = make_boss
    ship = build_ship(boss_id: boss.id, damage_multiplier_milli: 12_000).tap(&:save!)
    assert ship.update(status: "withdrawn")
    assert_equal [ boss.id, 12_000 ], ship.reload.then { |saved| [ saved.boss_id, saved.damage_multiplier_milli ] }
  end

  test "the multiplier is a whole number from 1 to 101,000,000 thousandths, in the model and the database" do
    top = Ship::MULTIPLIER_MILLI_RANGE.max
    assert_equal 101_000_000, top
    [ 0, -1, top + 1, nil ].each { |bad| assert_not build_ship(damage_multiplier_milli: bad).valid?, bad.inspect }
    assert build_ship(damage_multiplier_milli: 1).valid?
    assert build_ship(damage_multiplier_milli: top).valid?
    assert_raises(ActiveRecord::StatementInvalid) { Ship.transaction(requires_new: true) { build_ship(damage_multiplier_milli: 0).save!(validate: false) } }
    assert_raises(ActiveRecord::StatementInvalid) { Ship.transaction(requires_new: true) { build_ship(damage_multiplier_milli: top + 1).save!(validate: false) } }
    build_ship(damage_multiplier_milli: top).save!(validate: false)
  end

  test "no multiplier the game can compute is refused: the biggest base with the biggest bonus game.yml accepts, and the default bonus on any base" do
    biggest_bonus = Bosses::Config::MAX_BONUS_PERCENT * 10
    assert_operator Boss::HP_PER_HOUR_MILLI_RANGE.max * (1000 + biggest_bonus) / 1000, :<=, Ship::MULTIPLIER_MILLI_RANGE.max
    default = Bosses::Config.current.multiplier.max_bonus_milli
    assert Ship::MULTIPLIER_MILLI_RANGE.cover?(Boss::HP_PER_HOUR_MILLI_RANGE.max * (1000 + default) / 1000), "a 1000 HP an hour boss in the busiest week"
    ship = build_ship(damage_multiplier_milli: 2_000_000).tap(&:save!) # what a base of 1000 HP an hour gets with the default +100%
    assert_equal 2_000_000, ship.reload.damage_multiplier_milli
  end

  test "a user's data goes with them but a ship never takes a boss along" do
    boss = make_boss
    build_ship(boss_id: boss.id).save!
    @user.delete
    assert_equal 0, Ship.where(user_id: @user.id).count
    assert Boss.exists?(boss.id), "deleting a person's ships never deletes the boss"
  end
end
