require "test_helper"

# A browser sends a text box's line breaks as "\r\n" but its maxlength counts each as one character. The server must count them the same way,
# or text that fits in the box is refused on submit.
class LineBreakLengthTest < ActiveSupport::TestCase
  # Exactly `max` characters as the browser counts them, sent with CRLF line breaks.
  def crlf_text(max) = "#{"a\r\n" * 10}#{"b" * (max - 20)}"

  def assert_counts_line_breaks_once(record, field, max)
    record.public_send(:"#{field}=", crlf_text(max))
    record.valid?
    assert_empty record.errors[field], "#{field} at the limit"
    assert_equal max, record.public_send(field).length

    record.public_send(:"#{field}=", "#{crlf_text(max)}c")
    record.valid?
    assert_not_empty record.errors[field], "#{field} over the limit"
  end

  test "ship description" do
    assert_counts_line_breaks_once(Ship.new, :description, Ship::DESCRIPTION_MAX)
  end

  test "project idea" do
    assert_counts_line_breaks_once(Project.new, :idea, Project::IDEA_MAX)
  end

  test "staff notes" do
    assert_counts_line_breaks_once(ProjectReview.new, :note, ProjectReview::NOTE_MAX)
    assert_counts_line_breaks_once(UserNote.new, :body, UserNote::BODY_MAX)
  end

  test "quest description" do
    assert_counts_line_breaks_once(Quest.new, :description, Quests::Config.current.description_max_chars)
  end
end
