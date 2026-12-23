require "test_helper"

# Whole-name matching in the double-claim lookup. The boundaries are checked in Ruby (not with regex look-behinds, which raised RegexpError in production).
class UnifiedYsws::LookupNamesTest < ActiveSupport::TestCase
  def names?(text, name)
    lookup = UnifiedYsws::Lookup.allocate
    lookup.send(:names_project?, text, name)
  end

  test "a name is found as a whole word, at the ends of the text, and before sentence punctuation" do
    assert names?("Hackatime Projects: tool-test", "tool-test")
    assert names?("tool-test", "tool-test")
    assert names?("I built tool-test. It was fun", "tool-test")
    assert names?("(tool-test), mostly", "Tool-Test")
  end

  test "a name inside a longer name is not found" do
    refute names?("tool-test-webos", "tool-test")
    refute names?("my-tool-test", "tool-test")
    refute names?("tool-test.github.io", "tool-test")
    refute names?("mytool-test", "tool-test")
    refute names?("tool-tests", "tool-test")
  end

  test "names with regex characters and non-ASCII letters never raise" do
    assert names?("Projects: C++ (game) [v2]", "C++ (game) [v2]")
    refute names?("ÉcoleSite", "Site")
    assert_nothing_raised { names?("é" * 50 + " ÀB", "àb") }
  end
end
