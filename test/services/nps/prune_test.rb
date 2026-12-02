require "test_helper"
require "rake"

# Retention: free text is emptied after nps.comment_retention_days and last-seen times after nps.presence_retention_days; scores stay;
# whatever the flag says.
class Nps::PruneTest < ActiveSupport::TestCase
  NOW = Time.utc(2026, 11, 12, 12)

  setup do
    @user = users(:onboarded)
    @days = Nps::Config.current.comment_retention_days
  end

  def answer(age_days, doing_well: "some words", improve: "more words", comment: nil, score: 7)
    date = Date.new(2026, 11, 12) - age_days
    NpsResponse.create!(user: @user, score: score, doing_well: doing_well, improve: improve, comment: comment, answered_at: NOW - age_days.days, prompt_window_date: date)
  end

  test "free text older than the retention period is emptied (both answers and the legacy comment) and their scores kept" do
    old = answer(@days + 1, score: 3, comment: "legacy words")
    boundary_in = answer(@days - 1, score: 9)
    assert_equal 1, Nps::Prune.call(now: NOW).emptied
    assert_equal [ nil, nil, nil, 3 ], old.reload.then { |row| [ row.doing_well, row.improve, row.comment, row.score ] }
    assert_equal [ "some words", "more words" ], [ boundary_in.reload.doing_well, boundary_in.improve ]
  end

  test "one answer written and the other empty is emptied too, and it is safe to repeat" do
    answer(@days + 5, improve: nil)
    answer(@days + 6, doing_well: nil, improve: nil)
    assert_equal 1, Nps::Prune.call(now: NOW).emptied
    assert_equal 0, Nps::Prune.call(now: NOW).emptied
    assert_equal 2, NpsResponse.count
    assert_empty NpsResponse.where.not(doing_well: nil).or(NpsResponse.where.not(improve: nil))
  end

  test "it runs whether or not the flag is on" do
    answer(@days + 1)
    without_feature(:nps) { assert_equal 1, Nps::Prune.call(now: NOW).emptied }
  end

  test "last-seen times older than the presence retention are set to NULL, fresher ones stay" do
    days = Nps::Config.current.presence_retention_days
    old = NpsState.create!(user: @user, last_seen_at: NOW - days.days - 1.minute, last_answered_at: NOW - 30.days)
    fresh = NpsState.create!(user: users(:new_user), last_seen_at: NOW - days.days + 1.minute)
    assert_equal 1, Nps::Prune.call(now: NOW).last_seen_cleared
    assert_nil old.reload.last_seen_at
    assert_equal NOW - 30.days, old.last_answered_at, "only the last-seen time is cleared"
    assert_not_nil fresh.reload.last_seen_at
    assert_equal 0, Nps::Prune.call(now: NOW).last_seen_cleared
  end

  test "the rake task prunes with the configured retention and says how many" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("nps:prune")
    old = answer(@days + 1)
    kept = answer(1)
    NpsState.create!(user: @user, last_seen_at: Time.current - 8.days)
    Rake::Task["nps:prune"].reenable
    out, = capture_io { Rake::Task["nps:prune"].invoke }
    assert_match(/nps:prune emptied=1 last_seen_cleared=1/, out)
    assert_nil old.reload.doing_well
    assert_equal "some words", kept.reload.doing_well
  end
end
