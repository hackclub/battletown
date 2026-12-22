require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/bosses_helper"

# The tutorial guard's data rules (projects/battletown/DECISIONS.md, "Nobody ships a tutorial as it is"): Ship, Project, Tutorial and the config.
class TutorialGuardModelTest < ActiveSupport::TestCase
  include ShipsTestSupport
  include BossesHelper

  EXPLANATION = ("I swapped the tutorial's cows for my own sheep, added a score board, a pause menu and a save file, and redrew every sprite " \
                 "myself so it no longer looks like the guide at all.").freeze

  setup do
    @user = users(:onboarded)
    @project = make_project(@user)
  end

  def build_ship(**attrs)
    Ship.new({ user: @user, project: @project, status: "submitted", description: "Cows", repo_url: REPO, coded_seconds: 3600,
               window_start_date: Date.new(2026, 11, 9), window_end_date: Date.new(2026, 11, 9), daily_seconds: { "2026-11-09" => 3600 },
               submitted_at: Time.current }.merge(attrs))
  end

  def declaring(**attrs) = build_ship(**attrs).tap { |ship| ship.declaration_required = true }

  def minimum = Ships::Config.current.tutorial_own_min_chars

  # --- the ship ---

  test "the explanation is at least 120 characters after spaces and line breaks are collapsed, from game.yml" do
    assert_equal 120, minimum
    assert_operator EXPLANATION.length, :>, minimum
    assert declaring(tutorial_based: true, made_it_own: EXPLANATION).valid?

    padded = "a b #{' ' * 300}\n\n\n#{"\n" * 50}c"
    short = declaring(tutorial_based: true, made_it_own: padded)
    assert_not short.valid?
    assert_match(/at least 120 characters, you have 5/, short.errors[:made_it_own].to_sentence)

    exactly = declaring(tutorial_based: true, made_it_own: "x" * 120)
    assert exactly.valid?, exactly.errors.full_messages.to_sentence
    assert_not declaring(tutorial_based: true, made_it_own: "x" * 119).valid?
  end

  test "a yes with no explanation at all is refused, and so is a missing answer" do
    ship = declaring(tutorial_based: true)
    assert_not ship.valid?
    assert_includes ship.errors[:made_it_own].to_sentence, "you have 0"

    unanswered = declaring
    assert_not unanswered.valid?
    assert_equal [ "Tell us whether this is based on a tutorial, guide, jam or template." ], unanswered.errors[:tutorial_based]
  end

  test "a no needs nothing more, and clears any explanation or link left over" do
    ship = declaring(tutorial_based: false, made_it_own: EXPLANATION, tutorial_url: "https://jams.hackclub.com/x")
    assert ship.valid?, ship.errors.full_messages.to_sentence
    assert_nil ship.made_it_own
    assert_nil ship.tutorial_url
  end

  test "a draft, and a ship from before the question, are never asked" do
    assert build_ship(status: "draft", submitted_at: nil, repo_url: nil).valid?
    assert build_ship(status: "draft", submitted_at: nil, repo_url: nil, tutorial_based: true, made_it_own: "just started").valid?
    legacy = build_ship
    assert legacy.valid?
    legacy.save!
    assert_nil legacy.tutorial_based
    assert_not legacy.tutorial_based?
    assert legacy.reload.valid? # staff decisions on it later never ask the question
  end

  test "the explanation is at most 1000 characters and tidied" do
    assert declaring(tutorial_based: true, made_it_own: "y" * 1000).valid?
    too_long = declaring(tutorial_based: true, made_it_own: "y" * 1001)
    assert_not too_long.valid?
    assert too_long.errors.key?(:made_it_own)
    windows = declaring(tutorial_based: true, made_it_own: "  line one\r\nline two#{'z' * 130}  ")
    assert windows.valid?
    assert_equal "line one\nline two#{'z' * 130}", windows.made_it_own
  end

  test "the tutorial link must be a full https link, is tidied, and is dropped without a yes" do
    assert_equal "https://jams.hackclub.com/space", declaring(tutorial_based: true, made_it_own: EXPLANATION, tutorial_url: " https://JAMS.hackclub.com/space ").tap(&:valid?).tutorial_url
    [ "http://jams.hackclub.com", "ftp://x.example.com", "javascript:alert(1)", "https://nodot", "https://exa mple.com", "https://user@example.com/", "https://#{'a' * 300}.com" ].each do |bad|
      ship = declaring(tutorial_based: true, made_it_own: EXPLANATION, tutorial_url: bad)
      assert_not ship.valid?, bad
      assert ship.errors.key?(:tutorial_url), bad
    end
    assert_nil declaring(tutorial_based: false, tutorial_url: "https://jams.hackclub.com/x").tap(&:valid?).tutorial_url
    assert declaring(tutorial_based: true, made_it_own: EXPLANATION, tutorial_url: "").valid?
  end

  test "the answer is frozen once the ship is sent" do
    ship = declaring(tutorial_based: true, made_it_own: EXPLANATION)
    ship.save!
    assert_not ship.update(tutorial_based: false)
    assert_not ship.reload.update(made_it_own: "something else entirely, rewritten after the fact to look better " * 3)
    assert_includes ship.errors[:base].to_sentence, "cannot change"
    ship.reload.update!(status: "rejected", rejection_reason: "x", reviewer: users(:new_user), reviewed_at: Time.current) # a decision is not a change of the answer
  end

  test "a draft can still be changed, and its answer is kept when the ship is sent" do
    draft = build_ship(status: "draft", submitted_at: nil, tutorial_based: true, made_it_own: "short")
    draft.save!
    draft.assign_attributes(made_it_own: EXPLANATION, status: "submitted", submitted_at: Time.current, boss_id: make_boss.id) # sending a draft stamps its boss
    draft.declaration_required = true
    assert draft.save, draft.errors.full_messages.to_sentence
    assert_equal EXPLANATION, draft.reload.made_it_own
  end

  # --- the database says the same ---

  test "the database refuses a bad explanation or link even past the model" do
    ship = declaring(tutorial_based: true, made_it_own: EXPLANATION)
    ship.save!
    refused = ->(&change) { assert_raises(ActiveRecord::StatementInvalid) { ActiveRecord::Base.transaction(requires_new: true, &change) } }
    refused.call { ship.update_columns(made_it_own: "z" * 1001) }
    refused.call { ship.update_columns(tutorial_url: "http://insecure.example") }
    refused.call { ship.update_columns(tutorial_based: false) } # an explanation with no "yes"
    refused.call { ship.update_columns(made_it_own: "  ") } # a sent ship that says yes needs words
    refused.call { Project.where(id: @project.id).update_all(tutorial_url: "https://jams.hackclub.com/x") } # a link with no "yes"
    @project.update_columns(based_on_tutorial: true)
    refused.call { Project.where(id: @project.id).update_all(tutorial_url: "http://x.example.com") }
    assert_nothing_raised { Project.where(id: @project.id).update_all(tutorial_url: "https://jams.hackclub.com/x") }
  end

  test "nothing is required of the columns: a ship row from before the change is valid in the database" do
    values = raw_ship_values(@user, @project)
    assert_nothing_raised { insert_ship_sql!(values) }
    assert_nil Ship.find_by!(project_id: @project.id).tutorial_based
  end

  # --- the project ---

  test "a project starts with no answer, keeps a yes with its link, and drops the link without a yes" do
    assert_nil @project.based_on_tutorial
    assert_nil @project.tutorial_url
    @project.update!(based_on_tutorial: true, tutorial_url: " https://Jams.hackclub.com/space ")
    assert_equal "https://jams.hackclub.com/space", @project.reload.tutorial_url
    @project.update!(based_on_tutorial: false)
    assert_nil @project.reload.tutorial_url
    assert_equal false, @project.based_on_tutorial
    @project.update!(based_on_tutorial: nil, tutorial_url: "https://jams.hackclub.com/x")
    assert_nil @project.reload.tutorial_url
  end

  test "a project's tutorial link must be a full https link" do
    @project.assign_attributes(based_on_tutorial: true, tutorial_url: "http://jams.hackclub.com/space")
    assert_not @project.valid?
    assert_equal [ "should be a full link starting with https://" ], @project.errors[:tutorial_url]
    @project.tutorial_url = "https://#{'a' * 300}.com"
    assert_not @project.valid?
    assert_match(/too long/, @project.errors[:tutorial_url].to_sentence)
  end

  test "guide_key is untouched: still unused, still limited to sd and playground" do
    assert_nil @project.guide_key
    assert_equal %w[sd playground], Project::GUIDE_KEYS
  end

  # --- Tutorial and the config ---

  test "Tutorial counts what a person wrote after squishing, and normalises links" do
    assert_equal 5, Tutorial.own_length("  a   b \n\n c ")
    assert_equal 0, Tutorial.own_length(nil)
    assert_equal "https://example.com/Path", Tutorial.normalize_url("https://EXAMPLE.com/Path")
    assert_nil Tutorial.normalize_url("")
    assert_nil Tutorial.normalize_url(nil)
    assert_nil Tutorial.normalize_url("not a url")
  end

  test "the config reads the minimum and the reviewer's one-click reason, and refuses bad values" do
    config = Ships::Config.current
    assert_equal 120, config.tutorial_own_min_chars
    assert_includes config.changes_needed_reasons, config.tutorial_rejection_reason
    assert_not_includes config.reject_reasons, config.tutorial_rejection_reason
    assert_operator config.tutorial_rejection_reason.length, :<=, Ship::REASON_MAX
    assert_match(/make it your own/i, config.tutorial_rejection_reason)
    assert_match(/ship again/i, config.tutorial_rejection_reason)

    raw = Rails.application.config_for(:game).fetch(:ships)
    [ 0, -1, 1001, "120", nil, 1.5 ].each do |bad|
      assert_raises(ArgumentError, bad.inspect) { Ships::Config.from_hash(raw.merge(tutorial_own_min_chars: bad)) }
    end
    assert_raises(ArgumentError) { Ships::Config.from_hash(raw.merge(tutorial_rejection_reason: "Not one of the list")) }
    assert_raises(KeyError) { Ships::Config.from_hash(raw.except(:tutorial_own_min_chars)) }
    assert_equal 1000, Ships::Config.from_hash(raw.merge(tutorial_own_min_chars: 1000)).tutorial_own_min_chars
  end

  test "the reject quick reasons are their own list and never promise a re-ship" do
    config = Ships::Config.current
    assert_operator config.reject_reasons.size, :>=, 3
    config.reject_reasons.each { |reason| assert_no_match(/ship again|re-?ship/i, reason) }
    assert_empty config.reject_reasons & config.changes_needed_reasons
    assert Ships::Reject.reason_from(preset: config.reject_reasons.first, note: "").present?
    assert_raises(Ships::Reject::Invalid) { Ships::Reject.reason_from(preset: config.changes_needed_reasons.first, note: "") }
    assert_equal [ config.changes_needed_reasons.first ], Ships::RequestChanges.todos_from(preset: config.changes_needed_reasons.first, note: "")
    assert_raises(Ships::Reject::Invalid) { Ships::RequestChanges.todos_from(preset: config.reject_reasons.first, note: "") }
  end

  test "the Jams address is one constant" do
    assert_equal "https://jams.hackclub.com", Jams::URL
    assert_equal "Hack Club Jams", Jams::NAME
  end
end
