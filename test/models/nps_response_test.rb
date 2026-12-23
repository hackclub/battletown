require "test_helper"

class NpsResponseTest < ActiveSupport::TestCase
  setup { @user = users(:onboarded) }

  def build(**attrs) = NpsResponse.new({ user: @user, score: 8, answered_at: Time.current, prompt_window_date: Date.new(2026, 11, 12) }.merge(attrs))

  test "a score from 0 to 10 and no free text is valid (0 only exists on rows from before the scale became 1 to 10)" do
    (0..10).each { |score| assert build(score: score).valid?, score }
    assert_equal (1..10), NpsResponse::ASKED_SCORES, "what a person can pick now"
  end

  test "scores outside 0 to 10 and fractions are refused; no score at all is an entry with feedback only" do
    [ -1, 11, 100 ].each { |score| assert_not build(score: score).valid?, score.inspect }
    assert_not build(score: 7.5).valid?
    assert build(score: nil, improve: "More bosses.").valid?
    assert_not build(score: nil).scored?
    assert build.scored?
  end

  test "the database refuses a score outside 0 to 10, an unknown source and a box over its limit even if the model is skipped" do
    assert_raises(ActiveRecord::StatementInvalid) { build(score: 11).save!(validate: false) }
    assert_raises(ActiveRecord::StatementInvalid) { build(source: "carrier_pigeon").save!(validate: false) }
    assert_raises(ActiveRecord::StatementInvalid) { build(comment: "x" * 301).save!(validate: false) }
    %i[doing_well improve].each do |column|
      assert_raises(ActiveRecord::StatementInvalid, column.to_s) { build(column => "x" * 2001).save!(validate: false) }
    end
    assert build(doing_well: "x" * 2000, improve: "y" * 2000).save, "exactly 2000 is fine: a whole day's answers"
    assert build(score: nil, answered_at: Time.current + 2.days).tap { |row| row.save!(validate: false) }.persisted?, "a NULL score is allowed"
  end

  test "the model limits each box to a day's worth of text (2000; one answer is 300, checked where it is taken), the legacy comment to 300, and plain text" do
    assert_equal [ 300, 2000 ], [ NpsResponse::TEXT_MAX, NpsResponse::STORED_TEXT_MAX ]
    %i[doing_well improve].each do |column|
      assert_not build(column => "x" * 2001).valid?, column.to_s
      assert build(column => "x" * 2000).valid?, column.to_s
      assert_not build(column => "line one\nline two").valid?, column.to_s
      assert build(column => "<b>bold</b> & <script>alert(1)</script>").valid?, "markup is just text here: it is escaped where shown"
    end
    assert_not build(comment: "x" * 301).valid?
    assert_not NpsResponse::TEXT_JOINER.match?(/[[:cntrl:]]/), "the joiner keeps the text one plain line"
  end

  test "the source is one of the four channels, and Slack is the default for rows written before Orpheus" do
    assert_equal %w[slack_dm orpheus strip link], NpsResponse::SOURCES
    NpsResponse::SOURCES.each { |source| assert build(source: source).valid? }
    assert_not build(source: "email").valid?
    assert_equal "slack_dm", NpsResponse.new.source
  end

  test "answered_on is the person's local date of the answer unless it is given" do
    @user.update_columns(time_zone: "Pacific Time (US & Canada)")
    row = build(answered_at: Time.utc(2026, 12, 2, 3)).tap(&:save!)
    assert_equal Date.new(2026, 12, 1), row.answered_on
    assert_equal Date.new(2026, 12, 5), build(answered_at: Time.utc(2026, 12, 2, 3), answered_on: Date.new(2026, 12, 5)).tap(&:save!).answered_on
  end

  test "free_text? is true when either answer was written" do
    assert_not build.free_text?
    assert build(doing_well: "a").free_text?
    assert build(improve: "a").free_text?
    assert_not build(comment: "legacy").free_text?, "the legacy comment answers neither question"
  end

  test "the response row has no email column: the address is read from the user when it is needed" do
    assert_empty NpsResponse.column_names.grep(/email/)
  end

  test "one entry per person per local day, but another day or another person is fine; the prompt window may repeat" do
    build.save!
    assert_not build(score: 3, prompt_window_date: Date.new(2026, 11, 14)).valid?
    assert_raises(ActiveRecord::RecordNotUnique) { build(score: 3, prompt_window_date: Date.new(2026, 11, 14)).save!(validate: false) }
    assert build(answered_at: 1.day.from_now).valid?
    assert build(answered_at: 1.day.from_now).save!, "the same prompt window on another day is allowed"
    assert build(user: users(:new_user)).valid?
  end

  test "clean_text turns typed text into a stored answer" do
    assert_nil NpsResponse.clean_text(nil)
    assert_nil NpsResponse.clean_text("  \n\t ")
    assert_equal "a b c", NpsResponse.clean_text("  a\n\nb\t c \u0000")
    assert_equal "<i>hi</i>", NpsResponse.clean_text("<i>hi</i>")
  end

  test "deleting the user deletes their answers" do
    build.save!
    assert_difference -> { NpsResponse.count }, -1 do
      User.where(id: @user.id).delete_all
    end
  end
end
