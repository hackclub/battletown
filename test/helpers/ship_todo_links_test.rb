require "test_helper"

# A to-do line with a link: "[words](https://address)" or a bare https address becomes a real link that opens in a new tab; all else is escaped text.
class ShipTodoLinksTest < ActionView::TestCase
  include ShipsHelper

  test "a bracketed link shows its words as the link, in a new tab" do
    html = todo_html("Put a first and last name on [Hack Club Auth](https://auth.hackclub.com/identity/edit), not a handle. It doesn't have to be your legal name.")
    assert_dom_equal %(Put a first and last name on <a target="_blank" rel="noopener noreferrer" href="https://auth.hackclub.com/identity/edit">Hack Club Auth</a>, not a handle. It doesn't have to be your legal name.), html
  end

  test "a bare https address is a link labeled with its host" do
    assert_dom_equal %(See <a target="_blank" rel="noopener noreferrer" href="https://play.example.com/game?a=1&amp;b=2">play.example.com</a> now), todo_html("See https://play.example.com/game?a=1&b=2 now")
  end

  test "everything else is escaped, and only http and https become links" do
    html = todo_html(%(<script>alert(1)</script> [x](javascript:alert(1)) <b>bold</b> [a"b](https://e.com/"onmouseover="x)))
    assert_no_match(/<script|<b>/, html)
    assert_no_match(/href="javascript/, html)
    assert_includes html, "&lt;script&gt;"
    Nokogiri::HTML.fragment(html).css("a").each { |link| assert_equal %w[href rel target], link.attribute_nodes.map(&:name).sort }
  end

  test "plain text turns a link into words and its address" do
    assert_equal "Use [x] on Hack Club Auth (https://a.example/e).", Ships::TodoText.plain("Use [x] on [Hack Club Auth](https://a.example/e).")
  end
end
