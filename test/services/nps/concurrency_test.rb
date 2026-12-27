require "test_helper"

# Real threads on real connections (so no rolled-back transaction): two tabs answering at once, and an answer against a dismissal.
# The person's row lock and the unique [user, prompt window] index must leave exactly one outcome.
class Nps::ConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  NOW = Time.utc(2026, 11, 12, 12)
  WINDOW = Date.new(2026, 11, 11)

  setup { @user = users(:onboarded) } # onboarded 2026-11-10: the first ask was due on 2026-11-11

  teardown do
    NpsResponse.where(user_id: @user.id).delete_all
    NpsState.where(user_id: @user.id).delete_all
    AnalyticsEvent.where(user_id: @user.id, name: %w[nps_answered nps_prompt_dismissed]).delete_all
  end

  def race(*blocks)
    gate = Queue.new
    ready = Queue.new
    threads = blocks.map do |block|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          gate.pop
          [ :ok, block.call ]
        rescue StandardError => error
          [ :error, error ]
        end
      end
    end
    blocks.size.times { Timeout.timeout(20) { ready.pop } }
    blocks.size.times { gate << true }
    threads.map(&:value)
  end

  def answer(source = "orpheus")
    -> { Nps::Submit.call(user: User.find(@user.id), score: 9, source: source, window_date: WINDOW, now: NOW, improve: "More bosses") }
  end

  test "two tabs answering at once store one answer and one analytics event: one created, the other already" do
    outcomes = race(answer, answer, answer("strip"))

    assert(outcomes.all? { |kind, _| kind == :ok }, outcomes.inspect)
    assert_equal %i[already already created], outcomes.map { |_, result| result.status }.sort
    assert_equal 1, NpsResponse.where(user_id: @user.id).count
    assert_equal 1, AnalyticsEvent.where(user_id: @user.id, name: "nps_answered").count
    assert_equal NOW, NpsState.find_by!(user_id: @user.id).last_answered_at
  end

  test "two sends from the page and an Orpheus answer at once make one entry for the day, holding every answer once" do
    page = ->(words) { -> { Nps::Feedback.call(user: User.find(@user.id), score: "7", improve: words, now: NOW) } }
    outcomes = race(page.call("From tab one."), page.call("From tab two."), answer)

    assert(outcomes.all? { |kind, _| kind == :ok }, outcomes.inspect)
    statuses = outcomes.map { |_, result| result.status }
    assert_equal 1, statuses.count(:created), "one of them makes the entry: #{statuses.inspect}"
    assert_empty statuses - %i[created updated already]
    row = NpsResponse.where(user_id: @user.id).sole
    assert_equal [ "From tab one.", "From tab two.", "More bosses" ].sort, row.improve.split(" / ").sort, "every answer's words are kept once"
    assert_includes [ 7, 9 ], row.score, "the newest score wins, whichever answer ran last"
    assert_equal 1, AnalyticsEvent.where(user_id: @user.id, name: "nps_answered").count, "one event per entry and second: they all ran at the same instant"
  end

  test "an answer and a dismissal at once: exactly one closes the prompt and the streak never counts the loser" do
    outcomes = race(answer, -> { Nps::Dismiss.call(user: User.find(@user.id), via: "not_now", now: NOW) })

    assert(outcomes.all? { |kind, _| kind == :ok }, outcomes.inspect)
    state = NpsState.find_by!(user_id: @user.id)
    answered = NpsResponse.where(user_id: @user.id).count
    dismissed = state.dismissals_in_a_row
    assert_equal 1, answered + dismissed, "one write closed the prompt (answered=#{answered} dismissed=#{dismissed})"
  end
end
