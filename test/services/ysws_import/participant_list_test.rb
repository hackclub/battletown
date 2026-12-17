require "test_helper"

# Staff paste Terra's list of participants: parsing, adding, replacing.
class YswsImport::ParticipantListTest < ActiveSupport::TestCase
  List = YswsImport::ParticipantList

  def digests = YswsParticipant.where(ysws: "terra").order(:email_digest).pluck(:email_digest)
  def digest(email) = YswsParticipant.digest(email)
  def row!(email) = YswsParticipant.create!(ysws: "terra", email_digest: digest(email))

  test "entries may be separated by new lines, commas, semicolons or spaces, and are trimmed, lowercased and deduplicated" do
    parsed = List.parse("A@Example.com\n b@example.com, c@example.com;d@example.com   e@example.com\r\na@example.com\n\n")
    assert_equal %w[a@example.com b@example.com c@example.com d@example.com e@example.com], parsed.emails
    assert_equal 0, parsed.skipped
  end

  test "a pasted CSV column with a header line is read, and the header is not counted as skipped" do
    assert_equal [ [ "x@example.com", "y@example.com" ], 0 ], List.parse("Email\nx@example.com\n\"y@example.com\"\n").then { |p| [ p.emails, p.skipped ] }
    assert_equal 0, List.parse("e-mail\nx@example.com").skipped
  end

  test "entries that are not emails are skipped and counted" do
    parsed = List.parse("good@example.com\nnot an email\nnodomain@\n@nolocal.com\nplain@localhost\nok2@example.org")
    assert_equal %w[good@example.com ok2@example.org], parsed.emails
    assert_equal 6, parsed.skipped # "not", "an", "email", "nodomain@", "@nolocal.com", "plain@localhost"
  end

  test "a paste over the line cap, or over the size cap, is refused whole" do
    big = Array.new(List::MAX_LINES + 1) { |i| "p#{i}@example.com" }.join("\n")
    assert_match(/more than/, List.parse(big).error)
    assert_empty List.parse(big).emails
    assert_match(/too large/, List.parse("a" * (List::MAX_BYTES + 1)).error)
    assert_nil List.parse(big.lines.first(List::MAX_LINES).join).error
  end

  test "Add to list adds new emails, counts the ones already there, and never removes" do
    row!("old@example.com")
    result = List.load("terra", "old@example.com\nnew@example.com\nbad", mode: :add)
    assert_equal [ 1, 1, 1, 0, nil ], result.to_h.values
    assert_equal [ digest("new@example.com"), digest("old@example.com") ].sort, digests
    List.load("terra", "third@example.com", mode: :add)
    assert_equal 3, digests.size
  end

  test "Replace list makes the list exactly the paste" do
    row!("old@example.com")
    row!("keep@example.com")
    result = List.load("terra", "keep@example.com\nnew@example.com", mode: :replace)
    assert_equal [ 1, 1, 0, 1 ], result.to_h.values.first(4)
    assert_equal [ digest("keep@example.com"), digest("new@example.com") ].sort, digests
  end

  test "a paste with no valid email changes nothing, even when replacing" do
    row!("old@example.com")
    result = List.load("terra", "nothing useful here", mode: :replace)
    assert_match(/nothing changed/, result.error)
    assert_equal [ digest("old@example.com") ], digests
  end

  test "the eligibility check normalizes the way YswsShip does" do
    List.load("terra", "Mira.K@Example.com", mode: :add)
    assert YswsParticipant.listed?("terra", "  MIRA.k@example.com ")
    assert_not YswsParticipant.listed?("terra", "other@example.com")
    assert_not YswsParticipant.listed?("terra", nil)
    assert_not YswsParticipant.listed?("terra", "")
  end

  test "the stored value is a 64-hex digest, the same for any case or spacing, and a different app secret gives a different one" do
    List.load("terra", "Mira.K@Example.com", mode: :add)
    stored = YswsParticipant.sole
    assert_match(/\A[0-9a-f]{64}\z/, stored.email_digest)
    assert_equal stored.email_digest, digest("  MIRA.k@EXAMPLE.com\n")
    assert_not_equal digest("a@example.com"), digest("b@example.com")
    other = ActiveSupport::KeyGenerator.new("another secret key base", hash_digest_class: OpenSSL::Digest::SHA256)
    original = Rails.application.method(:key_generator)
    begin
      Rails.application.define_singleton_method(:key_generator) { other }
      assert_not_equal stored.email_digest, digest("mira.k@example.com")
    ensure
      Rails.application.singleton_class.send(:remove_method, :key_generator)
    end
    assert_equal stored.email_digest, digest("mira.k@example.com")
    assert_nil digest("  ")
    assert_raises(ActiveRecord::StatementInvalid) { ActiveRecord::Base.transaction(requires_new: true) { YswsParticipant.new(ysws: "terra", email_digest: "A" * 64).save!(validate: false) } }
  end

  test "no table or column holds the pasted address in plain text" do
    List.load("terra", "needle.person@example.com", mode: :add)
    assert_equal %w[created_at email_digest id ysws], YswsParticipant.column_names.sort
    assert_not_includes YswsParticipant.pluck(:email_digest, :ysws).flatten.join, "needle"
  end

  test "only Terra has a list" do
    assert_equal %w[terra], YswsImport::PARTICIPANT_PROGRAMS
    assert_not YswsParticipant.new(ysws: "crescent", email_digest: YswsParticipant.digest("a@example.com")).valid?
  end
end
