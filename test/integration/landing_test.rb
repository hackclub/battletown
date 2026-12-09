require "test_helper"
require_relative "../support/bosses_helper"

# The landing page is Armand's map (hero, signpost, boss, prizes, FAQ river, last call) with the product behaviours kept.
class LandingTest < ActionDispatch::IntegrationTest
  include BossesHelper

  setup do
    OmniAuth.config.test_mode = true
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  def add_users_until(total)
    (User.count...total).each { |i| User.create!(hca_uid: "ident!fighter#{i}", display_name: "Fighter #{i}") }
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  test "renders for signed-out visitors with the logo as the page heading" do
    get "/"
    assert_response :success
    assert_select "h1 img[alt='Battletown']", 1
    assert_select ".hero__tagline", /Build projects,\s+get gear/
    assert_select "title", text: "Battletown"
    assert_select "body.page--landing", 1
    assert_select ".landing[data-controller~='landing-map']", 1
  end

  test "headings run h1, then h2 sections with h3 items, never skipping a level" do
    get "/"
    levels = css_select("h1, h2, h3, h4").map { |h| h.name[1].to_i }
    assert_equal 1, levels.first
    assert_equal 1, levels.count(1)
    levels.each_cons(2) { |a, b| assert_operator b - a, :<=, 1, "heading levels jump from h#{a} to h#{b}" }
    [ "How it works", "Fight together", "FAQ" ].each { |text| assert_select "h2", text: text }
    assert_select "h2#prizes-title", text: /Pick a prize\s+to work toward/
    assert_select "h2#final-title", text: /Ready to join\s+the fight\?/
  end

  test "sections run in the map order" do
    get "/"
    classes = css_select(".landing > section").map { |node| node["class"].to_s.split.first }
    assert_equal %w[hero how blk blk blk blk], classes
    assert_equal %w[landing-title how-title boss-title prizes-title faq-title final-title], css_select(".landing > section").map { |node| node["aria-labelledby"] }
  end

  test "how it works is an ordered list of three signs with real text" do
    get "/"
    assert_select "ol.signpost > li.signpost__board", 3
    assert_select ".signpost h3", text: "Build"
    assert_select ".signpost h3", text: "Ship"
    assert_select ".signpost h3", text: "Get your prize"
    assert_select ".signpost__num[aria-hidden='true']", 3
    assert_select ".signpost__board--1 p", text: "Build your project, and count your hours"
    assert_select ".signpost__board--2 p", text: /Ship your project to hit the boss with your hours, and get coins/
    assert_select ".signpost__board--3 p", text: /When the boss is defeated, collect your winnings, and claim a prize from the armoury/
  end

  test "the call to action opens onboarding, and the landing offers no sign-in button" do
    get "/"
    assert_select ".hero a.cta[href='#{onboarding_path}'] .cta__label", text: "Sign up for free stickers"
    assert_select ".final a.cta.cta--big[href='#{onboarding_path}']", 1
    assert_select ".landing a.cta", 2 # hero and last call
    assert_select "form[action='/auth/hack_club']", 0
  end

  test "the hero has no sign-in line: the one way in is the hero button" do
    get "/"
    assert_select ".hero__signin-form, button.hero__signin", 0
    assert_select "form[action='/auth/hack_club']", 0
    assert_select ".hero a.cta", 1
    assert_no_match(/Already have an account/, response.body)
  end

  test "the boss health is a native progress bar with a text label" do
    get "/"
    assert_select ".fight__health progress.fight__bar[max='100'][aria-labelledby='landing-boss-health'][aria-describedby='landing-boss-label']", 1
    assert_select "#landing-boss-health", text: "Boss health"
    assert_select "#landing-boss-label.fight__label"
    assert_select ".fight__text p", text: "Each boss has a health bar. Every time someone ships a project, its hours hit the boss, so ship together to defeat it. A new boss appears the moment one falls."
    assert_select "#final-title", text: /Ready to join/
  end

  test "the boss's own name is on a plate under it and in the bar's spoken label, its picture and alt text stand in the arena" do
    boss = make_boss(hp: 100, name: "Gary the Garbage Collector", boss_image: make_boss_image(alt: "A garbage truck in a crown", width: 60, height: 30))
    get "/"
    assert_select ".arena > .fight__name span", text: "Gary the Garbage Collector"
    assert_select "#landing-boss-health", text: "Gary the Garbage Collector, boss health"
    assert_select ".arena img.fight__boss.fight__boss--own[alt='A garbage truck in a crown'][width='60'][height='30'][src^='/bosses/#{boss.id}/art']", 1
    assert_select ".arena img.fight__boss", 1
    assert_select ".fight__label", text: "100/100"
  end

  test "a boss with no picture of its own keeps the painting's boss, with its description, and still shows the name" do
    make_boss(hp: 100, name: "Boss One")
    get "/"
    assert_select ".arena img.fight__boss:not(.fight__boss--own)[alt*='armored boss']", 1
    assert_select ".arena img.fight__boss[src*='landing/boss']", 1
    assert_select ".fight__name span", text: "Boss One"
  end

  test "with no boss there is no name plate" do
    get "/"
    assert_select ".fight__name", 0
    assert_select "#landing-boss-health", text: "Boss health"
  end

  test "the HP text is painted over the boss's picture (the blade stood on it), and a long name wraps on its plate" do
    css = Rails.root.join("app/assets/stylesheets/landing.css").read
    cave = Rails.root.join("app/assets/stylesheets/landing_world_cave.css").read
    assert_match(/^\.landing \.fight__health \{ z-index: 1; \}/, css, "the bar is above the picture")
    name = cave[/\.fight \.arena \.fight__name \{([^}]*)\}/m, 1].to_s
    assert_match(/overflow-wrap: anywhere/, name)
    # Inside the arena by a skew's width (its corners lean out by about 1.5rem on a phone): at 320px a 100% wide plate touched the screen's edge.
    assert_match(/max-width: calc\(100% - 1\.5rem\)/, name)
    assert_match(/\.fight__boss--own \{[^}]*object-fit: contain/, cave, "any shape of picture fits the arena")
  end

  test "with no boss yet the bar is full and just says full health" do
    assert_equal 0, Boss.count
    get "/"
    assert_response :success
    assert_select ".fight progress[value='100']", text: "Full health"
    assert_select ".fight__label", text: "Full health"
    assert_no_match(/on its way/, css_select(".fight").text)
  end

  test "an untouched boss reads 500/500 on the bar and on the plate under it" do
    make_boss(hp: 500)
    get "/"
    assert_select ".fight progress[value='100']", text: "500/500"
    assert_select ".fight__label", text: "500/500"
    assert_no_match(/Full health/, css_select(".fight").text)
  end

  test "the boss bar reads the live boss's aggregate health in HP and nothing about people" do
    make_boss(hp: 100)
    user = User.create!(hca_uid: "ident!private", display_name: "Private Person")
    add_hours(user, Hours::Days.today("UTC"), 50 * HOUR) # coding alone does not hurt the boss
    ship_damage(user, 2 * HOUR, on: Time.current, multiplier_milli: 12_500) # 25 HP
    get "/"
    assert_select ".fight progress[value='75']"
    assert_select ".fight progress", text: "75/100"
    assert_select ".fight__label", text: "75/100"
    assert_no_match(/Private Person|ident!private/, response.body)
  end

  test "nothing on the landing page says a boss is weekly, and the fight copy says a new one arrives the moment one falls" do
    get "/"
    assert_no_match(/weekly boss/i, response.body)
    assert_no_match(/next boss is on its way/i, response.body)
    assert_select "meta[name='description']" do |meta|
      assert_no_match(/weekly/i, meta.first["content"])
    end
    assert_select ".faq__list p", text: /those hours also hit the boss\./
  end

  test "there is no separate fighter count line: the count lives in the button" do
    add_users_until(60)
    get "/"
    assert_select ".final__proof", 0
    assert_no_match(/locked in/, response.body)
  end

  test "the hero button says Sign up for free stickers and the old free-sticker caption is gone" do
    get "/"
    assert_select ".hero a.cta .cta__label", text: "Sign up for free stickers"
    assert_select ".hero__sticker", 0
    assert_no_match(/free sticker!/, response.body)
  end

  test "every image has an alt attribute and decorative ones are empty" do
    get "/"
    images = css_select("img")
    assert_operator images.size, :>=, 8
    images.each { |img| assert img.key?("alt"), "img #{img['src']} has no alt attribute" }
    assert_equal "Battletown", css_select(".hero__logo img").first["alt"]
    assert css_select(".hero__art").first["alt"].present?, "the hero painting should have a description"
    assert css_select(".fight__boss").first["alt"].present?, "the boss is content and needs a description"
    [ ".hero__wash", ".hero__swoosh", ".final__orpheus", ".prize img" ].each do |selector|
      assert_operator css_select(selector).size, :>=, 1, selector
      css_select(selector).each { |img| assert_equal "", img["alt"], "#{selector} is decoration and needs an empty alt" }
    end
  end

  test "the hero painting is served in four widths and only the big one is lazy-free" do
    get "/"
    art = css_select(".hero__art").first
    assert_equal "high", art["fetchpriority"]
    assert_equal "100vw", art["sizes"]
    assert_equal 4, art["srcset"].split(",").size
    assert_match(/ 1280w/, art["srcset"])
    assert_match(/ 3840w/, art["srcset"])
    css_select(".fight__boss, .final__orpheus, .prize img").each { |img| assert_equal "lazy", img["loading"], img["src"] }
  end

  test "landing assets resolve to same-origin digested files that are served" do
    get "/"
    assert_select "link[rel=stylesheet][href^='/assets/fonts-']", 1
    sources = css_select("img").map { |img| img["src"] } + css_select("img[srcset]").flat_map { |img| img["srcset"].split(",").map { |s| s.strip.split.first } }
    assert_operator sources.size, :>=, 8
    sources.uniq.each do |src|
      assert src.start_with?("/assets/"), "#{src} should be a same-origin asset"
      get src
      assert_response :success, src
    end
  end

  test "every landing image file is used by the page or the helper" do
    root = Rails.root.join("app/assets/images/landing")
    source = [ "app/views/landing", "app/helpers/landing_helper.rb", "app/assets/stylesheets/landing.css" ].flat_map { |path| Dir[Rails.root.join(path, "**/*").to_s] + [ Rails.root.join(path).to_s ] }
                .select { |path| File.file?(path) }.map { |path| File.read(path) }.join("\n")
    Dir[root.join("**/*.{svg,webp}").to_s].each do |file|
      relative = Pathname(file).relative_path_from(root).to_s
      stem = relative.sub(/-\d+(?=\.webp)/, "")
      next if relative.start_with?("prizes/") # Armand's photos wait for the final lineup (LandingHelper::PRIZE_ART)

      assert source.include?(relative) || source.include?(stem) || source.include?("landing/#{File.basename(relative, '.*').sub(/-\d+\z/, '')}"), "#{relative} is not referenced"
    end
    LandingHelper::PRIZE_ART.each_value { |path| assert Rails.root.join("app/assets/images", path).exist?, path }
  end

  test "every prize sits on a stone, however many prizes there are" do
    # The stylesheet has nine stones that repeat (9n+k), so the tenth prize and every one after it also has one.
    css = Rails.root.join("app/assets/stylesheets/landing.css").read
    (1..9).each { |k| assert_match(/\.landing \.prize:nth-child\(9n\+#{k}\) \{[^}]*--stone:/, css, "no stone for every 9n+#{k}th prize") }
    assert_no_match(/\.landing \.prize:nth-child\(\d+\) \{/, css, "a stone tied to one position would leave later prizes bare")
    12.times { |i| ShopItem.create!(key: "extra_#{i}", name: "Extra #{i}", description: "d", coins: 10, tier: "shop", kind: "regular", position: 100 + i) }
    get "/"
    assert_operator css_select(".shelf > li.prize").size, :>=, 12
  end

  test "lists every catalogue prize priced in hours" do
    get "/"
    assert_select ".prize", Prize.paid.size
    assert_select ".prize__hours", text: "2 hours"
    assert_select ".prize h3", text: "8BitDo Pro 2"
    assert_select ".prize h3", text: Prize.free_signup.name, count: 0
    Prize.paid.each { |prize| assert_select ".prize .prize__hours", text: prize.hours_text, minimum: 1 }
    assert_select ".prize img[src*='keychron-k2']", 1 # the one photo that matches a catalogue prize (the keyboard)
  end

  test "versions of one product collapse into one landing prize, other values stay" do
    base = Prize.paid.first
    [ [ "mouse_black", "Logitech G PRO X SUPERLIGHT 2 (black)" ], [ "mouse_white", "Logitech G PRO X SUPERLIGHT 2 (white)" ],
      [ "steam_25", "Steam gift card ($25)" ], [ "steam_50", "Steam gift card ($50)" ], [ "steam_100", "Steam gift card ($100)" ] ].each_with_index do |(key, name), i|
      ShopItem.create!(key: key, name: name, description: "", coins: 100, tier: "shop", kind: "regular", position: 900 + i)
    end
    get "/"
    assert_select ".prize h3", text: "Logitech G PRO X SUPERLIGHT 2", count: 1
    assert_select ".prize h3", text: /\(black\)|\(white\)/, count: 0
    assert_select ".prize h3", text: /Steam gift card/, count: 3
    assert_select ".prize", Prize.paid.size - 1
  end

  test "the stylesheet and controller carry the motion and focus rules" do
    css = Rails.root.join("app/assets/stylesheets/landing.css").read
    assert_match(/:focus-visible/, css)
    components = Rails.root.join("app/assets/stylesheets/components.css").read # the button's motion and focus rules are the shared .slab-btn
    assert_match(/prefers-reduced-motion: no-preference/, components)
    assert_match(/\.slab-btn:focus-visible/, components)
    assert Rails.root.join("app/javascript/controllers/landing_map_controller.js").exist?
  end

  test "pages carry no inline style attributes or inline scripts" do
    get "/"
    assert_select "[style]", 0
    assert_select "script:not([src]):not([nonce])", 0 # only the importmap and its loader, which carry the CSP nonce
  end

  test "shows a referral banner only for a known slug" do
    get "/"
    assert_select ".landing-referral", 0

    get "/haven"
    follow_redirect!
    assert_select ".landing-referral[role='status']", /Welcome from Haven/

    reset!
    get "/not-a-real-slug"
    assert_response :not_found
    get "/"
    assert_select ".landing-referral", 0
  end

  test "signed-in users who haven't onboarded are offered to continue setup" do
    sign_in_as users(:new_user)
    get "/"
    assert_response :success
    assert_select "a.cta[href='#{onboarding_path}'] .cta__label", text: "Continue setup", count: 2
    assert_select "form[action='/auth/hack_club']", 0
  end

  test "the landing has no header, so the hero is the top of the page and nothing signed-in shows" do
    get "/"
    assert_select "header.site-header, .site-header", 0
    assert_select ".hero__logo", 1
    assert_select "nav[aria-label='Your account']", 0
    assert_select "form[action='/auth/hack_club']", 0
  end

  test "three decorative stickers sit behind the hero button, for visitors and signed-in people alike" do
    get "/"
    assert_select ".hero .hero__cta .hero__stickers[aria-hidden='true'] img.hero__sticker-img[alt='']", 3
    assert_select ".hero .hero__cta > a.cta", 1
    assert_select ".hero__notes", 0
    sign_in_as users(:new_user)
    get "/"
    assert_select ".hero .hero__cta .hero__stickers img.hero__sticker-img[alt='']", 3
    assert_select ".hero a.cta .cta__label", text: "Continue setup"
  end

  def onboard_users_until(total)
    (User.onboarded.count...total).each { |i| User.create!(hca_uid: "ident!done#{i}", display_name: "Done #{i}", onboarded_at: Time.current) }
  end

  test "the hero button always says Sign up for free stickers; the last button is plain with 50 or fewer onboarded users and quotes the count from 51" do
    onboard_users_until(50)
    add_users_until(User.count + 5) # people who have not finished onboarding do not count
    get "/"
    assert_select ".hero a.cta .cta__label", text: "Sign up for free stickers"
    assert_select ".final a.cta--big .cta__label", text: "Join the fight"
    assert_select ".cta__count", 0
    onboard_users_until(51)
    get "/"
    assert_select ".hero a.cta .cta__label", text: "Sign up for free stickers"
    assert_select ".hero .cta__count", 0
    assert_select ".final a.cta--big .cta__label", text: "Join 51 other fighters"
    assert_select ".final a.cta--big .cta__count", text: "51"
    onboard_users_until(1_234)
    get "/"
    assert_select ".final .cta__count", text: "1,234"
    assert_select ".hero a.cta[href='/onboarding']", 1
  end

  test "onboarded users are redirected to the dashboard" do
    sign_in_as users(:onboarded)
    get "/"
    assert_redirected_to dashboard_path
  end
end
