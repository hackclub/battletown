require "test_helper"

# Landing page accessibility and plain language: the FAQ answer about coding time is a list of short rules, and the
# stylesheet keeps the footer, the sign-in link, the call to action and the prize names readable at large text sizes.
class LandingA11yTest < ActionDispatch::IntegrationTest
  CSS = Rails.root.join("app/assets/stylesheets/landing.css").read

  # The text of one rule block, from its selector to the closing brace (the rules here have no nested braces).
  def rule(selector)
    CSS[/^\s*#{Regexp.escape(selector)}\s*\{([^}]*)\}/m, 1] || flunk("no rule for #{selector}")
  end

  test "the landing FAQ gives a short coding time answer and links to the rules page" do
    get "/"
    details = css_select(".lc-faq details").find { |node| node.at_css("summary").text.strip == "What counts as coding time?" }
    assert details
    assert details.at_css("a[href='#{coding_time_docs_path}']")
  end

  test "FAQ answers use no relative dates and state the age range" do
    get "/"
    faq = css_select(".lc-faq details").map { |node| node.text.squish }.join(" ")
    assert_no_match(/this week|today|tomorrow|next week/i, faq)
    assert_select ".lc-faq details", text: /Any teen aged 13 to 18/
    assert_select ".lc-faq details", text: /runs until December 31, so ship your projects by then/
  end

  test "the footer and the sign-in link are on the page the stylesheet rules target" do
    get "/"
    assert_select "footer.site-footer nav[aria-label='Legal'] a", 4
    {
      "Hack Club" => "https://hackclub.com",
      "Terms & Privacy" => Legal::URL,
      "Fulfillment" => "https://forms.hackclub.com/bounty",
      "Security" => "https://security.hackclub.com"
    }.each do |label, href|
      assert_select "footer.site-footer nav[aria-label='Legal'] a[href='#{href}'][rel='noopener noreferrer']", text: label
    end
    assert_select "footer.site-footer .lc-foot__made", text: /Made with <3 by teenagers,\s*for teenagers/
    assert_select "footer.site-footer .site-footer__credit", text: "by @amber and @armand"
    assert_select "footer.site-footer .site-footer__credit a[href='https://hackclub.enterprise.slack.com/team/U07ABEP916X'][target='_blank'][rel='noopener']", text: "@armand"
    assert_select "footer.site-footer .site-footer__credit a[href='https://hackclub.enterprise.slack.com/team/U054VC2KM9P'][target='_blank'][rel='noopener']", text: "@amber"
    assert_select ".hero__signin-form", 0
  end

  test "the footer has no box and does not overlay the last section: in flow, navy on the sky" do
    block = rule("body:has(.landing) .site-footer")
    assert_match(/background: none/, block)
    assert_match(/color: var\(--color-navy\)/, block)
    assert_no_match(/position: absolute/, block)
    assert_no_match(/background: var\(--color-ink-blue\)/, CSS[/The footer sits in flow.*?\n\n/m].to_s)
  end

  test "the call to action can wrap and never drops below 24px" do
    cta = rule(".landing .cta")
    assert_no_match(/white-space:\s*nowrap/, cta)
    assert_match(/font: 400 clamp\(1\.5rem,/, cta)
  end
end
