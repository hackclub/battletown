require "test_helper"

class Dms::TemplateTest < ActiveSupport::TestCase
  test "fills {name} placeholders from symbol or string keys" do
    assert_equal "Hi Sam, 3 days!", Dms::Template.render("Hi {name}, {days} days!", { name: "Sam", "days" => 3 })
  end

  test "a missing or nil variable makes the text unrenderable, an empty string does not" do
    assert_nil Dms::Template.render("Hi {name}", {})
    assert_nil Dms::Template.render("Hi {name}", { name: nil })
    assert_equal "Hi ", Dms::Template.render("Hi {name}", { name: "" })
  end

  test "text with no placeholders renders as it is, even with no variables" do
    assert_equal "Plain", Dms::Template.render("Plain", nil)
  end

  test "inserted values are Slack-escaped but the author's own text is not" do
    assert_equal "<https://x.example|Open> Tom &amp; &lt;@U123&gt; &lt;!channel&gt;",
                 Dms::Template.render("<https://x.example|Open> {name}", { name: "Tom & <@U123> <!channel>" })
  end

  test "url templates percent-encode values, except a variable ending in _url which is inserted whole" do
    assert_equal "https://x.example/p?name=a+b%26c", Dms::Template.render("https://x.example/p?name={name}", { name: "a b&c" }, escape: :url)
    assert_equal "https://signed.example/x?s=1", Dms::Template.render("{link_url}", { link_url: "https://signed.example/x?s=1" }, escape: :url)
  end

  test "plain mode leaves values alone and variables lists each name once" do
    assert_equal "a & b", Dms::Template.render("{x}", { x: "a & b" }, escape: :none)
    assert_equal %w[a b], Dms::Template.variables("{a} {b} {a}")
  end
end
