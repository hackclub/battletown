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

  test "a line break inside a to-do is a br, and the text around it stays escaped" do
    html = todo_html("Fix <b>this</b>\nthen see https://play.example.com/x\nlast")
    assert_dom_equal %(Fix &lt;b&gt;this&lt;/b&gt;<br>then see <a target="_blank" rel="noopener noreferrer" href="https://play.example.com/x">play.example.com</a><br>last), html
    assert_dom_equal "one line", todo_html("one line")
  end

  test "plain text and the one-line key read a break as a space" do
    assert_equal "Fix the demo and say where", Ships::TodoText.plain("Fix the demo\nand say where").squish
    assert_equal Ships::TodoText.key("Fix the demo and say where"), Ships::TodoText.key("Fix the demo\nand  say where")
    assert_equal [ "Fix the demo\nand say where" ], Ships::TodoText.unique([ "Fix the demo\nand say where", "fix the demo and say where" ])
  end
end
