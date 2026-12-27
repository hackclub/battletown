require "test_helper"

# Where an NPS entry was answered and where the person came from: the stored visit (Nps::DayEntry), the labelled guess for entries without
# one (Nps::Origin), and the tally. Nothing here writes a guess.
class Nps::OriginTest < ActiveSupport::TestCase
  NOW = Time.utc(2026, 11, 12, 12)

  setup do
    @user = users(:onboarded)
    @other = users(:new_user)
    NpsState.for_user(@user).update!(last_answered_at: NOW - 1.day)
  end

  def visit(user: @user, at: NOW - 1.hour, **tags) = AnalyticsVisit.create!(visit_key: SecureRandom.urlsafe_base64(16), user: user, started_at: at, **tags)

  def entry(user: @user, at: NOW, source: "link", visit: nil, **extra)
    NpsResponse.create!(user: user, score: 9, improve: "More.", source: source, answered_at: at, prompt_window_date: at.to_date,
                        analytics_visit_id: visit&.id, **extra)
  end

  def found(response) = Nps::Origin.for([ response ]).fetch(response.id)

  # --- storing the visit ---

  test "a new entry stores the visit of the request, a later answer the same day keeps it and a visit only fills an empty one" do
    first = visit(referral_slug: "ada")
    result = Nps::Feedback.call(user: @user, score: "9", doing_well: "Bosses.", visit: first, now: NOW)
    assert result.created?
    assert_equal first.id, result.response.analytics_visit_id

    later = visit(at: NOW + 1.hour, utm_source: "slack")
    Nps::Feedback.call(user: @user, score: "8", improve: "Faster.", visit: later, now: NOW + 2.hours)
    assert_equal first.id, NpsResponse.sole.analytics_visit_id, "the first answer's visit stays"

    NpsResponse.sole.update_columns(analytics_visit_id: nil)
    Nps::Feedback.call(user: @user, improve: "More shop.", score: "8", visit: later, now: NOW + 3.hours)
    assert_equal later.id, NpsResponse.sole.analytics_visit_id, "an entry with no visit takes the next one"
  end

  test "with no visit nothing is stored, and the entry is saved all the same" do
    result = Nps::Feedback.call(user: @user, score: "9", doing_well: "Bosses.", now: NOW)
    assert result.created?
    assert_nil result.response.analytics_visit_id
  end

  test "the same words sent again still fill an empty visit, without touching the entry's own columns" do
    row = entry(at: NOW - 3.hours, improve: "More.")
    stamp = row.updated_at
    result = NpsState.transaction do
      Nps::DayEntry.write(user: @user, state: NpsState.for_user(@user).lock!, score: nil, texts: { doing_well: nil, improve: "More." }, source: "link",
                          window_date: nil, now: NOW, visit: visit)
    end
    assert result.updated?
    assert_not_nil row.reload.analytics_visit_id
    assert_equal stamp, row.updated_at
  end

  test "the visit goes when its trail is deleted: the answer stays" do
    row = entry(visit: visit)
    AnalyticsVisit.find(row.analytics_visit_id).destroy!
    assert_nil row.reload.analytics_visit_id
    assert row.persisted?
  end

  # --- what each entry says ---

  test "the answered chip says where the answer was given" do
    labels = { "orpheus" => "Orpheus prompt", "strip" => "Phone strip", "link" => "Feedback page", "slack_dm" => "Slack DM" }
    labels.each_with_index do |(source, label), index|
      assert_equal label, found(entry(user: User.create!(hca_uid: "o-#{source}-#{index}"), source: source)).answered_label
    end
  end

  test "a stored visit gives chips for what is there, and nothing for what is not" do
    full = found(entry(visit: visit(utm_source: "slack", utm_medium: "dm", utm_campaign: "launch", referral_slug: "ada", referrer_kind: "search",
                                    in_app: "slack", entry_route: "ysws_landings#show")))
    assert_equal [ "utm slack / dm / launch", "Referral ada", "From search", "Slack browser", "Entry: ysws landings" ], full.chips
    assert_not full.guessed?

    bare = found(entry(user: @other, visit: visit(user: @other, referrer_kind: "direct", in_app: "none")))
    assert_empty bare.chips
    assert_equal Nps::Origin::DIRECT, bare.came_from
  end

  test "a visit tagged with all three values of a short link is shown as that link" do
    ShortLink.create!(slug: "slack-dm", utm_source: "slack", utm_medium: "dm", utm_campaign: "launch", destination_path: "/")
    one = found(entry(visit: visit(utm_source: "slack", utm_medium: "dm", utm_campaign: "launch")))
    assert_equal [ "Short link /slack-dm" ], one.chips
    assert_equal "Short link /slack-dm", one.came_from

    other = found(entry(user: @other, visit: visit(user: @other, utm_source: "slack", utm_medium: "dm", utm_campaign: "other")))
    assert_equal [ "utm slack / dm / other" ], other.chips
  end

  # --- the guess for entries with no stored visit ---

  test "an entry with no visit is guessed from the person's newest visit at or before the answer, within a day" do
    visit(at: NOW - 10.hours, utm_source: "older")
    newest = visit(at: NOW - 3.hours, utm_source: "newest")
    visit(at: NOW + 1.hour, utm_source: "after") # after the answer: never
    visit(user: @other, at: NOW - 1.hour, utm_source: "someone-else")
    row = entry

    one = found(row)
    assert one.guessed?
    assert_equal newest, one.visit
    assert_equal [ "utm newest" ], one.chips
    assert_nil row.reload.analytics_visit_id, "a guess is never stored"
  end

  test "no guess from a visit more than a day before the answer, and none for a Slack DM answer" do
    visit(at: NOW - 25.hours, utm_source: "old")
    assert_empty found(entry).chips
    assert_not found(entry(user: @other)).guessed?

    visit(user: @other, at: NOW - 1.hour, utm_source: "x")
    slack = found(entry(user: @other, source: "slack_dm", at: NOW - 2.days))
    assert_empty slack.chips
    assert_equal Nps::Origin::OLD_SLACK_LINK, slack.came_from
  end

  test "a stored visit wins over a newer one the person has" do
    stored = visit(at: NOW - 5.hours, utm_source: "stored")
    visit(at: NOW - 1.hour, utm_source: "newer")
    one = found(entry(visit: stored))
    assert_not one.guessed?
    assert_equal [ "utm stored" ], one.chips
  end

  test "many entries are read in a fixed number of queries" do
    rows = Array.new(5) { |index| entry(user: User.create!(hca_uid: "many-#{index}")) }.each { |row| visit(user: row.user, utm_source: "x") }
    queries = 0
    counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { Nps::Origin.for(rows) }
    assert_operator queries, :<=, 3
  end

  # --- the tally ---

  test "the tally counts where entries were answered and where they came from, with unknown for none and the guesses counted apart" do
    entry(source: "orpheus", visit: visit(utm_campaign: "launch"))
    entry(user: @other, source: "strip", at: NOW - 1.day, visit: visit(user: @other, referrer_kind: "search"))
    third = User.create!(hca_uid: "tally-3")
    entry(user: third, source: "link") # no visit and none to guess
    fourth = User.create!(hca_uid: "tally-4")
    entry(user: fourth, source: "link")
    visit(user: fourth, utm_source: "discord") # guessed

    tally = Nps::Origin.tally(NpsResponse.all)
    assert_equal({ "Orpheus prompt" => 1, "Phone strip" => 1, "Feedback page" => 2 }, tally.answered)
    assert_equal({ "Campaign launch" => 1, "From search" => 1, "Unknown" => 1, "utm source discord" => 1 }, tally.came_from)
    assert_equal [ 4, 1 ], [ tally.total, tally.guessed ]
  end
end
