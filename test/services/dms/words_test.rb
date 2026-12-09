require "test_helper"

# Dms::Words: the article and the singular that DM copy needs ("an 8.3% bonus", "1 minute"), for every number an editor's template can be filled with.
class Dms::WordsTest < ActiveSupport::TestCase
  test "a number takes the article of its first spoken word" do
    %w[8 8.3% 80% 83 81.5% 89.5% 800 8,000 11 11.7% 18 18% 11,000 18,000].each { |text| assert_equal "an", Dms::Words.article(text), text }
    %w[1 2.5% 3 4% 5 6 7 9 10% 12.5% 13 15% 17 19 20% 70 100 110 118 180 1,800 0.8%].each { |text| assert_equal "a", Dms::Words.article(text), text }
  end

  test "a word takes the article of its first letter" do
    assert_equal "an", Dms::Words.article("extra")
    assert_equal "a", Dms::Words.article("session")
  end

  test "with_article puts the article in front of the text" do
    assert_equal "an 8.3%", Dms::Words.with_article("8.3%")
    assert_equal "an 11.7%", Dms::Words.with_article("11.7%")
    assert_equal "a 10%", Dms::Words.with_article("10%")
    assert_equal "a 12.5%", Dms::Words.with_article("12.5%")
  end

  test "count is singular only for exactly one, and groups thousands" do
    assert_equal "1 minute", Dms::Words.count(1, "minute")
    assert_equal "0 minutes", Dms::Words.count(0, "minute")
    assert_equal "20 minutes", Dms::Words.count(20, "minute")
    assert_equal "1 coin", Dms::Words.count(1, "coin")
    assert_equal "1,200 coins", Dms::Words.count(1200, "coin")
  end
end
