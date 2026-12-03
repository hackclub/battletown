require "test_helper"

class NpsResponseTest < ActiveSupport::TestCase
  setup { @user = users(:onboarded) }

  def build(**attrs) = NpsResponse.new({ user: @user, score: 8, answered_at: Time.current, prompt_window_date: Date.new(2026, 11, 12) }.merge(attrs))

  test "a score from 0 to 10 and no free text is valid (0 only exists on rows from before the scale became 1 to 10)" do
    (0..10).each { |score| assert build(score: score).valid?, score }
    assert_equal (1..10), NpsResponse::ASKED_SCORES, "what a person can pick now"
  end

  test "scores outside 0 to 10, fractions and blanks are refused" do
    [ -1, 11, 100, nil ].each { |score| assert_not build(score: score).valid?, score.inspect }
    assert_not build(score: 7.5).valid?
  end

  test "the database refuses a score outside 0 to 10, an unknown source and an answer over 300 characters even if the model is skipped" do
    assert_raises(ActiveRecord::StatementInvalid) { build(score: 11).save!(validate: false) }
    assert_raises(ActiveRecord::StatementInvalid) { build(source: "carrier_pigeon").save!(validate: false) }
    %i[doing_well improve comment].each do |column|
      assert_raises(ActiveRecord::StatementInvalid, column.to_s) { build(column => "x" * 301).save!(validate: false) }
    end
    assert build(doing_well: "x" * 300, improve: "y" * 300).save, "exactly 300 is fine"
  end

  test "the model limits each answer to 300 characters and plain text" do
    %i[doing_well improve].each do |column|
      assert_not build(column => "x" * 301).valid?, column.to_s
      assert_not build(column => "line one\nline two").valid?, column.to_s
      assert build(column => "<b>bold</b> & <script>alert(1)</script>").valid?, "markup is just text here: it is escaped where shown"
    end
  end

  test "the source is one of the three channels, and Slack is the default for rows written before Orpheus" do
    assert_equal %w[slack_dm orpheus strip], NpsResponse::SOURCES
    NpsResponse::SOURCES.each { |source| assert build(source: source, prompt_window_date: Date.new(2026, 11, 12) + NpsResponse::SOURCES.index(source)).valid? }
    assert_not build(source: "email").valid?
    assert_equal "slack_dm", NpsResponse.new.source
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

  test "one answer per person per prompt window, but another window or another person is fine" do
    build.save!
    assert_not build(score: 3).valid?
    assert_raises(ActiveRecord::RecordNotUnique) { build(score: 3).save!(validate: false) }
    assert build(prompt_window_date: Date.new(2026, 11, 14)).valid?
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
