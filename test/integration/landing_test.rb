require "test_helper"
require_relative "../support/bosses_helper"

# The landing page is Armand's containers layout (hero, sale strip, how does it work, prizes, FAQ, last call) with the product behaviours kept.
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
    assert_select ".hero__tagline", /Make projects,\s+Fight bosses,\s+Get loot/
    assert_select "title", text: "Battletown"
    assert_select "body.page--landing", 1
    assert_select ".landing[data-controller~='landing-events']", 1
  end

  test "headings run h1, then h2 sections with h3 items, never skipping a level" do
    get "/"
    levels = css_select("h1, h2, h3, h4").map { |h| h.name[1].to_i }
    assert_equal 1, levels.first
    assert_equal 1, levels.count(1)
    levels.each_cons(2) { |a, b| assert_operator b - a, :<=, 1, "heading levels jump from h#{a} to h#{b}" }
    [ "How does it work?", "Prizes", "FAQ" ].each { |text| assert_select "h2", text: text }
    assert_select "h2#prizes-title", text: "Prizes"
    assert_select "h2#final-title", text: /Ready to join\s+the fight\?/
  end

  test "sections run in the wireframe's order" do
    get "/"
    assert_equal %w[landing-title how-title prizes-title faq-title final-title], css_select(".landing section[aria-labelledby]").map { |node| node["aria-labelledby"] }
  end

  test "how does it work says more coding time is more damage is more prizes, with the equation" do
    get "/"
    assert_select "#how-title", text: "How does it work?"
    assert_select ".lc-how__line", text: "More time coding = more damage = more prizes"
    assert_select ".lc-eq .lc-eq__boss", 1
    assert_select ".lc-eq .icon--clock", 1
  end

  test "the call to action opens onboarding, and the landing offers no sign-in button" do
    get "/"
    assert_select ".hero a.cta[href='#{onboarding_path}'] .cta__label", text: "Pick your prize"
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

  test "the boss in the equation is the standing boss's own picture, or the painting's boss while it has none" do
    get "/"
    assert_select ".lc-eq img.lc-eq__boss[src*='landing/boss']", 1
    make_boss(hp: 100, name: "Gary the Garbage Collector", boss_image: make_boss_image(alt: "A garbage truck in a crown", width: 60, height: 30))
    Rails.cache.clear
    get "/"
    assert_select ".lc-eq img.lc-eq__boss[width='60'][height='30'][src^='/bosses/']", 1
  end

  test "the landing shows nothing about people from the boss data" do
    make_boss(hp: 100)
    user = User.create!(hca_uid: "ident!private", display_name: "Private Person")
    add_hours(user, Hours::Days.today("UTC"), 50 * HOUR) # coding alone does not hurt the boss
    ship_damage(user, 2 * HOUR, on: Time.current, multiplier_milli: 12_500) # 25 HP
    get "/"
    assert_no_match(/Private Person|ident!private/, response.body)
  end

  test "nothing on the landing page says a boss is weekly" do
    get "/"
    assert_no_match(/weekly boss/i, response.body)
    assert_no_match(/next boss is on its way/i, response.body)
    assert_select "meta[name='description']" do |meta|
      assert_no_match(/weekly/i, meta.first["content"])
    end
    assert_select ".lc-faq__list p", text: /those hours also hit the boss\./
  end

  test "there is no separate fighter count line: the count lives in the button" do
    add_users_until(60)
    get "/"
    assert_select ".final__proof", 0
    assert_no_match(/locked in/, response.body)
  end

  test "the hero button says Sign up for free stickers and the old free-sticker caption is gone" do
    get "/"
    assert_select ".hero a.cta .cta__label", text: "Pick your prize"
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
    [ ".hero__wash", ".final__orpheus", ".lc-prize img" ].each do |selector|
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
    css_select(".lc-eq__boss, .final__orpheus, .lc-prize img").each { |img| assert_equal "lazy", img["loading"], img["src"] }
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

  test "every prize is listed, however many prizes there are" do
    # The stylesheet has nine stones that repeat (9n+k), so the tenth prize and every one after it also has one.
    css = Rails.root.join("app/assets/stylesheets/landing.css").read
    (1..9).each { |k| assert_match(/\.landing \.prize:nth-child\(9n\+#{k}\) \{[^}]*--stone:/, css, "no stone for every 9n+#{k}th prize") }
    assert_no_match(/\.landing \.prize:nth-child\(\d+\) \{/, css, "a stone tied to one position would leave later prizes bare")
    12.times { |i| ShopItem.create!(key: "extra_#{i}", name: "Extra #{i}", description: "d", coins: 10, tier: "shop", kind: "regular", position: 100 + i) }
    get "/"
    assert_operator css_select(".lc-shelf > li.lc-prize").size, :>=, 12
  end

  test "lists every catalogue prize priced in hours" do
    get "/"
    assert_select ".lc-prize", Prize.paid.size
    assert_select ".lc-prize__hours", text: "2 hours"
    assert_select ".lc-prize h3", text: "8BitDo Pro 2"
    assert_select ".lc-prize h3", text: Prize.free_signup.name, count: 0
    Prize.paid.each { |prize| assert_select ".lc-prize .lc-prize__hours", text: prize.hours_text, minimum: 1 }
    assert_select ".lc-prize img[src*='keychron-k2']", 1 # the one photo that matches a catalogue prize (the keyboard)
  end

  test "versions of one product collapse into one landing prize, other values stay" do
    base = Prize.paid.first
    [ [ "mouse_black", "Logitech G PRO X SUPERLIGHT 2 (black)" ], [ "mouse_white", "Logitech G PRO X SUPERLIGHT 2 (white)" ],
      [ "steam_25", "Steam gift card ($25)" ], [ "steam_50", "Steam gift card ($50)" ], [ "steam_100", "Steam gift card ($100)" ] ].each_with_index do |(key, name), i|
      ShopItem.create!(key: key, name: name, description: "", coins: 100, tier: "shop", kind: "regular", position: 900 + i)
    end
    get "/"
    assert_select ".lc-prize h3", text: "Logitech G PRO X SUPERLIGHT 2", count: 1
    assert_select ".lc-prize h3", text: /\(black\)|\(white\)/, count: 0
    assert_select ".lc-prize h3", text: /Steam gift card/, count: 3
    assert_select ".lc-prize", Prize.paid.size - 1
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

  test "the hero button says Pick your prize and the last one Join Battletown; the pill under the hero button quotes the count from 51" do
    onboard_users_until(50)
    add_users_until(User.count + 5) # people who have not finished onboarding do not count
    get "/"
    assert_select ".hero a.cta .cta__label", text: "Pick your prize"
    assert_select ".final a.cta--big .cta__label", text: "Join Battletown"
    assert_select ".lc-pill", 0
    onboard_users_until(51)
    ProcessCache.clear if ProcessCache.respond_to?(:clear)
    get "/"
    assert_select ".lc-pill", text: "Join 51 others"
    assert_select ".hero a.cta[href='/onboarding']", 1
  end

  test "onboarded users are redirected to the dashboard" do
    sign_in_as users(:onboarded)
    get "/"
    assert_redirected_to dashboard_path
  end
end
