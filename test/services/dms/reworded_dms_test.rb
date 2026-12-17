require "test_helper"
require_relative "../../support/pacing_helper"
require Rails.root.join("db/migrate/20261216180000_reword_ship_streak_and_commit_dms")

# Armand's wording for the ship reminder, the last call, the streak saver and the commit reminder (2026-12-16): the migration writes it, each message keeps one
# active wording, and every wording fills in from the values its own code passes (a {variable} with no value would make the message unsendable).
class Dms::RewordedDmsTest < ActiveSupport::TestCase
  include PacingHelper

  VALUES = {
    "ship_reminder_dm" => { window_text: "4 h 30 min", project: "Space Farm" },
    "ship_last_call" => { left_text: "30 minutes", project: "Space Farm" },
    "streak_saver" => { streak_days: 4, mark_minutes: 15, next_bonus: "8.3%", freeze_note: "" },
    "commit_reminder" => { uncommitted_text: "1 h 30 min", project: "Space Farm" }
  }.freeze

  setup do
    seed_pacing
    ActiveRecord::Migration.suppress_messages { 2.times { RewordShipStreakAndCommitDms.new.up } } # twice: safe to repeat
  end

  test "each reworded message has one active wording, and it fills in from its own values" do
    texts = VALUES.to_h do |key, values|
      active = DmMessage.find_by!(key: key).variants.where(active: true).to_a
      assert_equal 1, active.size, key
      [ key, Dms::Template.render(active.first.body, values) ]
    end
    assert_equal "it has been 4 h 30 min since you last shipped Space Farm!!!! :arcadius-panic: ship now to stay on track!", texts["ship_reminder_dm"]
    assert_equal "you have around 30 minutes of coding left on Space Farm until your rate starts being deflated!!! Ship now to keep the full rate! :cat-lock-in:", texts["ship_last_call"]
    assert_equal "Your 4-day streak is waiting on you! coding 15 minutes before midnight would make your streak bonus 8.3% so you can get more coins!!!", texts["streak_saver"]
    assert_equal "You've coded about 1 h 30 min on Space Farm since your last commit!! Commit regularly to avoid deflation!!", texts["commit_reminder"]
  end

  test "the second drafts are kept but inactive, and the costing message keeps its wording" do
    assert_equal [ false, false ], [ %w[ship_reminder_dm coins], %w[commit_reminder short] ].map { |key, label| DmMessage.find_by!(key: key).variants.find_by!(label: label).active }
    assert_includes DmMessage.find_by!(key: "ship_costing").variants.sole.body, "Shipping now stops it."
  end
end
