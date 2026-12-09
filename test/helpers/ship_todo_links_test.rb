require "test_helper"

# A to-do line with a link: "[words](https://address)" or a bare https address becomes a real link that opens in a new tab; all else is escaped text.
class ShipTodoLinksTest < ActionView::TestCase
  include ShipsHelper

  test "the phrase Hack Club Auth is a link to where a name is edited, in a new tab" do
    html = todo_html("Update your first and last name on Hack Club Auth. Don't use a handle, but a preferred name is fine.")
    assert_dom_equal %(Update your first and last name on <a target="_blank" rel="noopener noreferrer" href="https://auth.hackclub.com/identity/edit">Hack Club Auth</a>. Don't use a handle, but a preferred name is fine.), html
  end

  test "a bare https address is a link labeled with its host" do
    assert_dom_equal %(See <a target="_blank" rel="noopener noreferrer" href="https://play.example.com/game?a=1&amp;b=2">play.example.com</a> now), todo_html("See https://play.example.com/game?a=1&b=2 now")
  end

  test "everything else is escaped, and only http and https become links" do
    html = todo_html(%(<script>alert(1)</script> [x](javascript:alert(1)) <b>bold</b> https://e.com/"onmouseover="x))
    assert_no_match(/<script|<b>/, html)
    assert_no_match(/href="javascript/, html)
    assert_includes html, "&lt;script&gt;"
    Nokogiri::HTML.fragment(html).css("a").each { |link| assert_equal %w[href rel target], link.attribute_nodes.map(&:name).sort }
  end

  test "plain text turns a link into words and its address" do
    assert_equal "Use Hack Club Auth (https://auth.hackclub.com/identity/edit) or a.example (https://a.example/e) now", Ships::TodoText.plain("Use Hack Club Auth or https://a.example/e now")
  end

  test "to-dos that read the same are one: trimmed, any case, old link markup ignored, the first kept" do
    lines = [ "Add a README", "  add a  readme ", "Update your name on Hack Club Auth.", "Update your name on [Hack Club Auth](https://x.example/y).", "", "Fix the demo" ]
    assert_equal [ "Add a README", "Update your name on Hack Club Auth.", "Fix the demo" ], Ships::TodoText.unique(lines)
  end
end
