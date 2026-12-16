require "test_helper"

# Landing page accessibility and plain language: the FAQ answer about coding time is a list of short rules, and the
# stylesheet keeps the footer, the sign-in link, the call to action and the prize names readable at large text sizes.
class LandingA11yTest < ActionDispatch::IntegrationTest
  CSS = Rails.root.join("app/assets/stylesheets/landing.css").read

  # The text of one rule block, from its selector to the closing brace (the rules here have no nested braces).
  def rule(selector)
    CSS[/^\s*#{Regexp.escape(selector)}\s*\{([^}]*)\}/m, 1] || flunk("no rule for #{selector}")
  end

  # The short rules list is its own partial (pages/_coding_time_rules), shown in the pop-up on the onboarding pledge. It came off
  # the docs page on 2026-12-16 (Armand: "get rid of" it there), so it is read here by itself.
  def rules = @rules ||= Nokogiri::HTML.fragment(ApplicationController.render(partial: "pages/coding_time_rules"))

  def rules_items = rules.css("ul > li").map { |li| li.text.squish }

  test "the landing FAQ gives a short coding time answer and links to the rules page" do
    get "/"
    details = css_select(".lc-faq details").find { |node| node.at_css("summary").text.strip == "What counts as coding time?" }
    assert details
    assert details.at_css("a[href='#{coding_time_docs_path}']")
  end

  test "the coding time rules are a list of one-rule sentences of 20 words or fewer" do
    items = rules_items
    assert_equal 6, items.size
    items.each do |text|
      text.split(/(?<=[.!?])\s+/).each { |sentence| assert_operator sentence.split.size, :<=, 20, sentence }
    end
  end

  test "the coding time rules keep every rule and define Hackatime once, in plain words" do
    text = rules.at_css(".prose").text.squish
    assert_equal 1, text.scan("Hackatime is a free tool that tracks the time you spend coding.").size
    assert_match(/Only time tracked with Hackatime while you build your project counts/, text)
    assert_match(/Never add extra hours/, text)
    assert_match(/Time spent reading docs or watching videos does not count/, text)
    assert_match(/art usually counts only up to about a third of your project time/, text)
    assert_match(/only count toward one You Ship We Ship program/, text)
    assert_match(/before the program started does not count/, text)
    assert_no_match(/inflate|capped|—/, text)
  end

  test "FAQ answers use no relative dates and state the age range" do
    get "/"
    faq = css_select(".lc-faq details").map { |node| node.text.squish }.join(" ")
    assert_no_match(/this week|today|tomorrow|next week/i, faq)
    assert_select ".lc-faq details", text: /Any teen aged 13 to 18/
    assert_select ".lc-faq details", text: /runs for at least a month/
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
    assert_match(/font-size: clamp\(1\.5rem,/, rule(".landing .cta--big"))
  end

  test "prize names wrap inside their card" do
    assert_match(/overflow-wrap: anywhere/, rule(".landing .prize h3"))
  end
end
