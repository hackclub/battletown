require "test_helper"

# The full coding-time rules live on their own page; the landing FAQ gives the short version and links to it (Armand, 2026-11-30).
class CodingTimeDocsTest < ActionDispatch::IntegrationTest
  test "the rules page says what counts" do
    get coding_time_docs_path
    assert_response :success
    assert_select "h1", "What counts as coding time"
    assert_select "h2", "Linking projects"
    assert_select "p", /counts for a third/
  end

  test "the landing FAQ links to the full rules" do
    get root_path
    assert_select "a[href=?]", coding_time_docs_path, text: "Read the full rules"
  end
end
