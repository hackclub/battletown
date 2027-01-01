require "test_helper"

# The public docs at /docs: a few short pages, one topic per address, a numbered contents list, previous and next links, and
# pictures under the sentences they show (Armand, 2026-12-15). Six pages, about the size of Fallen's docs, with no sign-up
# walk-through and no terminal commands (Armand, 2026-12-16).
class DocsTest < ActionDispatch::IntegrationTest
  include ProfilesHelper

  PARTIALS = Rails.root.join("app/views/pages/docs")

  def path_for(page) = page.slug == "start" ? docs_path : docs_section_path(page.slug)

  test "every page opens signed out, with its title and every section the contents list names" do
    DocsHelper::PAGES.each do |page|
      get path_for(page)
      assert_response :success, page.slug
      assert_select "h1", page.title
      page.sections.each do |id, title|
        assert_select "h2##{id}", { text: title, count: 1 }, "#{page.slug} has no section #{id}"
        assert_select ".docs__sections a[href='##{id}']", 1
      end
      assert_select ".prose h2", page.sections.size, "#{page.slug} has a section the contents list does not name"
    end
  end

  test "the contents list numbers every page in order and marks the open one" do
    get docs_section_path("shipping")
    numbered = DocsHelper::PAGES.each_with_index.map { |page, index| "#{index + 1}#{page.title}" }
    assert_equal numbered, css_select(".docs__pages > li > a").map { |link| link.text.strip }
    assert_select ".docs__pages a[aria-current=page]", text: "#{DocsHelper::SLUGS.index("shipping") + 1}Shipping and review", count: 1
  end

  test "previous and next walk the pages in order, with no previous on the first and no next on the last" do
    get docs_path
    assert_select "a[rel=prev]", 0
    assert_select "a[rel=next][href=?]", docs_section_path(DocsHelper::PAGES[1].slug)
    get docs_section_path(DocsHelper::PAGES.last.slug)
    assert_select "a[rel=next]", 0
    assert_select "a[rel=prev][href=?]", docs_section_path(DocsHelper::PAGES[-2].slug)
  end

  test "an unknown page is not found" do
    get "/docs/nothing-here"
    assert_response :not_found
  end

  test "the coding-time page keeps its old address" do
    assert_equal "/docs/coding-time", coding_time_docs_path
    get coding_time_docs_path
    assert_select "h1", "What counts as coding time"
    assert_select "a[href=?]", projects_path, text: "here"
  end

  test "the pages quote the game's own numbers" do
    get docs_section_path("coins")
    assert_select "#bonuses ~ ul li", /#{Teams::Config.current.max_size} people/
  end

  test "the docs stay short: at most six pages, none of them a sign-up walk-through, and no terminal commands" do
    assert_operator DocsHelper::PAGES.size, :<=, 6
    assert_not_includes DocsHelper::SLUGS, "setup"
    PARTIALS.glob("*.erb").each { |file| assert_no_match(/git (add|commit|push|init)|docs_code/, file.read, file.basename.to_s) }
  end

  test "the copy says Battletown and team, never the old names" do
    PARTIALS.glob("*.erb").each do |file|
      text = file.read
      assert_no_match(/Battle Town|BattleTown/, text, file.basename.to_s)
      assert_no_match(/\bcrews?\b/i, text, file.basename.to_s)
    end
  end

  test "every picture a page asks for is listed with alt text and has its file" do
    asked = PARTIALS.glob("*.erb").flat_map { |file| file.read.scan(/docs_(shot|video) "([a-z0-9-]+)"/) }.uniq
    missing = asked.reject do |kind, slug|
      entry = DocsHelper.media[slug]
      entry && entry["alt"].to_s.length > 20 && entry["kind"] == kind &&
        DocsHelper.media_file?(kind == "video" ? "videos/docs/#{slug}.mp4" : "images/docs/#{slug}.webp")
    end
    assert_empty missing.map(&:last), "pictures the docs ask for that are missing or have no alt text"
  end

  test "no docs page has the site footer, and the landing page still does" do
    DocsHelper::PAGES.each do |page|
      get path_for(page)
      assert_select "footer", 0, page.slug
    end
    get root_path
    assert_select "footer.site-footer", 1
  end

  test "a signed-out visitor's way back from the docs is the round back button to the landing page" do
    DocsHelper::PAGES.each do |page|
      get path_for(page)
      assert_select ".docs__masthead a.shop-hud__back[href=?][aria-label='Back to Battletown']", root_path, 1, page.slug
      assert_select ".docs__masthead a.shop-hud__back svg[aria-hidden=true]", 1
    end
  end

  test "a signed-in player's way back from the docs goes to the dashboard" do
    sign_in_as users(:onboarded)
    get docs_section_path("shipping")
    assert_response :success
    assert_select ".docs__masthead a.shop-hud__back[href=?][aria-label='Back to Battletown']", dashboard_path, 1
    assert_select "footer", 0
  end

  test "the FAQ answers whether the daily bar is a rule and whether not shipping often costs anything, with the numbers from the game config" do
    get docs_section_path("faq")
    assert_select "h3", text: "Is the daily coding bar a rule?"
    assert_select "h3", text: "Do I lose out if I don't ship often?"
    game = Rails.application.config_for(:game)
    assert_select ".prose p", text: /\ANo\. It is the pace you picked.*#{game.dig(:streaks, :quick_minutes)} minutes of coding a day/
    assert_select ".prose p", text: /\AA little\. Time past #{game.dig(:coins, :deflation_start_hours)} hours in one ship counts for less coins/
    assert_select ".prose p a[href=?]", "#{docs_section_path('coins')}#bonuses", text: "streak"
    assert_no_match(/\b\d+ coins? (an|per|a) hour/i, css_select(".prose").text)
  end
end
