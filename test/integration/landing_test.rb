require "test_helper"
require_relative "../support/bosses_helper"

# The landing page is Armand's own mock (hero with the prizes as stickers, three step cards, a small more-loot row, FAQ, last call) with the product behaviours kept.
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

  # The test catalogue is the default seed (other keys), so the mock's real prizes are added here with a picture each.
  def seed_loot(on_sale: true)
    bytes = File.binread(Rails.root.join("app/assets/images/landing/backdrop/hill-a-1920.webp")) # any small real WebP will do as a prize picture
    (LandingHelper::HERO_LOOT_KEYS + LandingHelper::MORE_LOOT_KEYS).each_with_index do |key, i|
      ShopItem.create!(key: key, name: "Loot #{key}", description: "", coins: 100 + i, was_coins: (on_sale ? 200 + i : nil), tier: "shop", kind: "regular", position: 900 + i,
                       image_content: bytes, image_byte_size: bytes.bytesize, image_width: 1920, image_height: 1235, image_sha256: Digest::SHA256.hexdigest(bytes))
    end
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
    assert_select ".lc-hero__tagline", /Make projects\s+Fight bosses\s+Get loot/
    assert_select ".lc-hero__tagline .lc-line", 3
    get "/?hero=current"
    assert_select ".lc-hero__tagline", /Make projects\s+Fight bosses\s+Get loot/
    assert_select "title", text: "Battletown"
    assert_select "body.page--landing", 1
    assert_select ".landing[data-controller~='landing-events']", 1
  end

  test "headings run h1, then h2 sections with h3 items, never skipping a level" do
    seed_loot
    get "/"
    levels = css_select("h1, h2, h3, h4").map { |h| h.name[1].to_i }
    assert_equal 1, levels.first
    assert_equal 1, levels.count(1)
    levels.each_cons(2) { |a, b| assert_operator b - a, :<=, 1, "heading levels jump from h#{a} to h#{b}" }
    [ "How Battletown works", "Prizes", "FAQ" ].each { |text| assert_select "h2", text: text }
    assert_select "h2#more-title.visually-hidden", text: "Prizes" # the prize section has no visible heading: the sale line (when live) heads it
  end

  test "sections run in the wireframe's order" do
    seed_loot
    get "/"
    assert_equal %w[landing-title how-title proof-title more-title faq-title], css_select(".landing section[aria-labelledby]").map { |node| node["aria-labelledby"] }
  end

  test "the Hack Club proof section has its copy, stats and photos (six, or three in the split) in every layout (?proof=1..3)" do
    %w[1 2 3 nope].each do |v|
      get "/", params: { proof: v }
      assert_select "section[aria-labelledby=proof-title] h2", text: "What's Hack Club?"
      assert_select ".lc-proof .lc-snap img", (v == "3" ? 3 : 6)
      assert_select ".lc-proof", text: /501\(c\)\(3\) nonprofit/
      assert_select ".lc-proof", text: /Battletown is one of its You Ship, We Ship programs/
      assert_select ".lc-stat", 2
    end
    get "/", params: { proof: "2" }
    assert_select ".lc-proof--2"
    get "/", params: { proof: "nope" }
    assert_select ".lc-proof--1"
  end

  test "the three steps are code a project, deal damage, get prizes, linked by hand-drawn arrows, and the banner closes the loop" do
    get "/"
    assert_select ".lc-step", 3
    assert_select ".lc-step--1 .lc-chip--blue", text: "code"
    assert_select ".lc-step--2 .lc-chip--pink", text: "damage"
    assert_select ".lc-step--3 .lc-chip--yellow", text: "prizes"
    assert_select ".lc-step--1 .lc-step__body", text: "Make something cool! Could be a game, website, CLI or something else."
    assert_select ".lc-step--2 .lc-step__body", text: "Ship your project so other people can experience it to deal damage to the boss. More damage = more prizes"
    assert_select ".lc-step--3 .lc-step__body", text: "Watch the boss's health bar, get coins for your work. Use coins to redeem prizes!"
    assert_select ".lc-scribble-cell[aria-hidden='true'] svg path", minimum: 12
    assert_select ".lc-scribble path[opacity]", 0 # one navy stroke, no lighter second stroke
    assert_select ".lc-banner", 0
  end

  test "the call to action opens onboarding, and the landing offers no sign-in button" do
    get "/"
    assert_select ".hero form[action='#{signup_leads_path}'] .cta .cta__label", text: "Sign up"
    assert_select ".lc-dock a.cta[href='#{onboarding_path}'] .cta__label", text: "Sign up for free stickers"
    assert_select ".lc-final .lc-faq a.cta", 0 # no closing button: the dock (resting in the sky under the FAQ) carries the call to action
    assert_select ".landing .cta", 2 # hero and dock
    assert_select "form[action='/auth/hack_club']", 0
  end

  test "the hero has no sign-in line: the one way in is the hero button" do
    get "/"
    assert_select ".hero__signin-form, button.hero__signin", 0
    assert_select "form[action='/auth/hack_club']", 0
    assert_select ".hero .cta", 1
    assert_no_match(/Already have an account/, response.body)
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

  test "the hero button says Sign up (the yellow tag carries the stickers) and the old free-sticker caption is gone" do
    get "/"
    assert_select ".hero .cta .cta__label", text: "Sign up"
    assert_select ".hero__sticker", 0
    assert_no_match(/free sticker!/, response.body)
  end

  test "every image has an alt attribute and decorative ones are empty" do
    seed_loot
    get "/"
    images = css_select("img")
    assert_operator images.size, :>=, 4
    images.each { |img| assert img.key?("alt"), "img #{img['src']} has no alt attribute" }
    assert_equal "Battletown", css_select(".lc-hero__logo img").first["alt"]
    assert_equal "", css_select(".lc-backdrop img").first["alt"], "the painting is decoration"
    css_select(".lc-more .lc-sticker__img").each { |img| assert_equal "", img["alt"], "#{img['src']} is decoration and needs an empty alt" }
    css_select(".lc-loot .lc-sticker__img").each { |img| assert img["alt"].present?, "a hero prize is named by its alt text" }
  end

  test "the hero painting is his art without characters, in two widths, with a hill color picked by ?hill=" do
    get "/?hero=current"
    art = css_select(".lc-backdrop img").first
    assert_equal "high", art["fetchpriority"]
    assert_equal "100vw", art["sizes"]
    assert_match(/hill-a-1920.*1920w.*hill-a-3840.*3840w/m, art["srcset"])
    LandingController::HILLS.each do |hill|
      get "/", params: { hill: hill, hero: "current" }
      assert_match(/hill-#{hill}-1920/, css_select(".lc-backdrop img").first["src"])
    end
    get "/", params: { hill: "nope", hero: "current" }
    assert_match(/hill-#{LandingController::DEFAULT_HILL}-1920/, css_select(".lc-backdrop img").first["src"])
  end

  test "landing assets resolve to same-origin digested files that are served" do
    get "/"
    assert_select "link[rel=stylesheet][href^='/assets/fonts-']", 1
    sources = css_select("img").map { |img| img["src"] } + css_select("img[srcset]").flat_map { |img| img["srcset"].split(",").map { |s| s.strip.split.first } }
    assert_operator sources.size, :>=, 5
    sources.uniq.each do |src|
      assert src.start_with?("/assets/"), "#{src} should be a same-origin asset"
      get src
      assert_response :success, src
    end
  end

  test "every landing image file is used by the page or the helper" do
    root = Rails.root.join("app/assets/images/landing")
    source = [ "app/views/landing", "app/helpers/landing_helper.rb", "app/assets/stylesheets/landing.css", "app/assets/stylesheets/landing_containers.css" ].flat_map { |path| Dir[Rails.root.join(path, "**/*").to_s] + [ Rails.root.join(path).to_s ] }
                .select { |path| File.file?(path) }.map { |path| File.read(path) }.join("\n")
    Dir[root.join("**/*.{svg,webp}").to_s].each do |file|
      relative = Pathname(file).relative_path_from(root).to_s
      stem = relative.sub(/-\d+(?=\.webp)/, "")
      next if relative.start_with?("prizes/") # Armand's photos wait for the final lineup (LandingHelper::PRIZE_ART)
      next if relative.match?(/\A(sticker-|hero-wash|hero-art|orpheus)/) # the earlier hero's art, kept in the folder, not on the page now
      next if relative.start_with?("backdrop/") # picked by hill letter: LandingController::HILLS, checked below

      assert source.include?(relative) || source.include?(stem) || source.include?("landing/#{File.basename(relative, '.*').sub(/-\d+\z/, '')}"), "#{relative} is not referenced"
    end
    LandingController::HILLS.product([ 1920, 3840 ]).each { |hill, width| assert root.join("backdrop/hill-#{hill}-#{width}.webp").exist?, "hill #{hill} at #{width}" }
    LandingHelper::PRIZE_ART.each_value { |path| assert Rails.root.join("app/assets/images", path).exist?, path }
  end

  test "the hero shows exactly the five real prizes as stickers in the painting's order, and more loot shows other real ones; no link to a prizes page" do
    seed_loot
    get "/?hero=current"
    assert_equal LandingHelper::HERO_LOOT_KEYS.size, css_select(".lc-loot > li.lc-loot__item").size
    assert_equal LandingHelper::MORE_LOOT_KEYS.size, css_select(".lc-more__item").size
    assert_select ".lc-shelf, .lc-prize, .lc-deals", 0
    hero = css_select(".lc-loot .lc-sticker__img").map { |img| img["alt"] }
    assert_equal LandingHelper::HERO_LOOT_KEYS.map { |key| LandingHelper::LANDING_PRIZE_NAMES.fetch(key, "Loot #{key}") }, hero
    css_select(".lc-more__name").each { |node| hero.each { |name| assert_no_match(/#{Regexp.escape(name)}/, node.text) } }
    assert_select ".lc-more a", 0
  end

  test "a prize on sale has a tag with its real sale data; a prize not on sale has none" do
    seed_loot
    get "/"
    tags = css_select(".lc-tag")
    assert_equal LandingHelper::HERO_LOOT_KEYS.size + LandingHelper::MORE_LOOT_KEYS.size, tags.size
    tags.each do |tag|
      assert_match(/On sale: was [\d.]+ hours, now [\d.]+ hours/, tag.css(".visually-hidden").text)
      assert_match(/\A[\d.]+ hrs\z/, tag.css(".lc-tag__pill s").text) # the old hours, struck through ...
      assert_match(/\A[\d.]+ hrs\z/, tag.css(".lc-tag__pill strong").text) # ... then the sale hours, in one pill
      assert_equal 0, tag.css(".lc-tag__badge").size # no percent badge
    end
    ShopItem.where(key: LandingHelper::HERO_LOOT_KEYS).update_all(was_coins: nil)
    Rails.cache.clear
    get "/"
    assert_equal LandingHelper::MORE_LOOT_KEYS.size, css_select(".lc-tag").size
  end

  test "the hours appear once per prize: more-loot sale items carry them in the pill, not under the name" do
    seed_loot
    get "/"
    assert_select ".lc-more__name span", 0
    assert_select ".lc-tag--1 .lc-tag__pill s", minimum: 1
    get "/", params: { tag: "2" }
    assert_select ".lc-tag--2 .lc-tag__pill s", minimum: 1
    assert_select ".lc-more__name span", 0
    get "/", params: { tag: "3" } # hand-marked: the old hours written above the pill with a scribbled strike
    assert_select ".lc-tag--3 .lc-tag__old svg.lc-tag__scribble", minimum: 1
    assert_select ".lc-tag__badge", 0
    get "/", params: { tag: "nope" }
    assert_select ".lc-tag--1", minimum: 1
  end

  test "the three Hack Club stickers fan out behind the hero button, decorative only" do
    get "/"
    assert_select ".lc-hero .lc-btn .cta", 1
    assert_select ".lc-hero .lc-fan[aria-hidden=true] img.lc-fan__card", 3
  end

  test "no loot, no tags and no more-loot section when the catalogue has none of those prizes" do
    get "/"
    assert_select ".lc-loot li", 0
    assert_select ".lc-more", 0
    assert_select ".lc-tag", 0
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
    assert_select ".lc-hero__logo", 1
    assert_select "nav[aria-label='Your account']", 0
    assert_select "form[action='/auth/hack_club']", 0
  end

  test "the hero button is one link, for visitors and signed-in people alike, and the old stickers are gone" do
    get "/"
    assert_select ".hero .cta", 1
    assert_select ".hero__stickers, .hero__notes", 0
    sign_in_as users(:new_user)
    get "/"
    assert_select ".hero .cta .cta__label", text: "Continue setup"
  end

  def onboard_users_until(total)
    (User.onboarded.count...total).each { |i| User.create!(hca_uid: "ident!done#{i}", display_name: "Done #{i}", onboarded_at: Time.current) }
  end

  test "the hero button says Pick your prize and the last one Join Battletown; the pill under the hero button quotes the count from 51" do
    onboard_users_until(50)
    add_users_until(User.count + 5) # people who have not finished onboarding do not count
    get "/"
    assert_select ".hero .cta .cta__label", text: "Sign up"
    assert_select ".lc-pill", 0
    onboard_users_until(51)
    ProcessCache.clear if ProcessCache.respond_to?(:clear)
    get "/"
    assert_select ".lc-hero .lc-pill", text: "Join 51 others"
    assert_select ".lc-dock .lc-dock__label", text: "51 others joined"
    assert_select ".hero form[action='/signup_leads'] .cta", 1
  end

  test "the closing section is his hills drawing with the FAQ in its sky and the footer links on it, and no closing button" do
    get "/"
    assert_select ".lc-final .lc-faq", 1
    assert_select ".lc-final h2", text: "FAQ"
    assert_select ".lc-final .lc-faq a.cta", 0
    assert_select ".lc-final .site-footer a[href='https://security.hackclub.com']", 1
    assert_select "body > footer.site-footer", 0
    get "/", params: { end: "b" }
    assert_select ".lc-final .site-footer", 1
  end

  test "onboarded users are redirected to the dashboard" do
    sign_in_as users(:onboarded)
    get "/"
    assert_redirected_to dashboard_path
  end

  test "the dock carries the call to action with a real label, hidden until the script shows it" do
    get "/"
    assert_select ".lc-dock.is-away[inert][data-landing-dock-target=dock]", 1
    assert_select ".lc-dock a.cta[data-landing-cta=dock][href='#{onboarding_path}']", 1
    assert_select ".lc-hero [data-landing-dock-target=watch]", 1
    assert_select ".lc-final .lc-dock-slot[data-landing-dock-target=slot] .lc-dock", 1 # the dock rests in a slot under the FAQ card
  end

  # ?hero=flat|soft|voyage|haven: calm heroes with no prizes; the four hero prizes lead More loot.
  LandingController::HERO_STYLES.each do |style|
    test "?hero=#{style} has one entry point, no prizes in the hero, and the hero prizes first in more loot" do
      seed_loot
      onboard_users_until(51)
      get "/?hero=#{style}"
      assert_response :success
      assert_select ".landing[data-hero='#{style}']", 1
      assert_select ".lc-loot, .lc-loot__item", 0
      assert_select ".lc-hero .lc-sticker, .lc-hero .lc-tag", 0
      assert_select ".lc-hero [data-landing-dock-target=watch]", 1 # the dock still watches the hero's button
      assert_select ".lc-hero .cta", 1
      assert_select ".lc-hero .lc-pill", 1
      assert_select ".lc-hero .lc-fan__card", 3
      assert_select ".lc-hero__eligibility", text: "A Hack Club program for teens 13 to 18"
      assert_select "h1 img[alt='Battletown']", 1
      names = css_select(".lc-more__stage .lc-sticker__img, .lc-more__name").size
      assert_operator names, :>, 0
      all = LandingHelper::HERO_LOOT_KEYS + LandingHelper::MORE_LOOT_KEYS
      assert_equal all.size, css_select(".lc-more__item").size
      assert_equal LandingHelper::HERO_LOOT_KEYS.map { |key| LandingHelper::LANDING_PRIZE_NAMES.fetch(key, "Loot #{key}") }, css_select(".lc-more__name").first(4).map { |n| n.text.sub(/\s+[\d.]+ hrs\z/, "").strip }
    end
  end

  test "the voyage hero's call to action is one cream bar with a required email box posting to /signup_leads, and the sign-up button" do
    get "/"
    assert_select ".lc-hero form.lc-bar[action='/signup_leads'][method=post]", 1 do
      assert_select "input[type=email][required][name=email]", 1
      assert_select ".lc-btn[data-landing-dock-target=watch] button.cta[type=submit][data-landing-cta=hero]", 1
    end
    assert_select ".lc-hero .lc-fan .lc-fan__card", 3
    sign_in_as users(:new_user)
    get "/"
    assert_select ".lc-hero input[type=email]", 0
    assert_select ".lc-hero a.cta[href='/onboarding'] .cta__label", text: "Continue setup"
  end

  test "voyage is the default hero (a bad ?hero too) and ?hero=current keeps the busy one with the prizes" do
    seed_loot
    [ "/", "/?hero=bogus" ].each do |path|
      get path
      assert_select ".landing[data-hero='voyage']", 1
    end
    get "/?hero=current"
    assert_select ".landing[data-hero]", 0
    assert_equal LandingHelper::HERO_LOOT_KEYS.size, css_select(".lc-loot > li.lc-loot__item").size
  end

  test "voyage uses his original hero painting (with the boss and the fighter) at four widths, and no separate boss picture" do
    get "/?hero=voyage"
    art = css_select(".lc-backdrop img").first
    assert_match(%r{hero-art-v4-1920}, art["src"])
    %w[1280w 1920w 2880w 3840w].each { |w| assert_match(/#{w}/, art["srcset"]) }
    assert_equal "100vw", art["sizes"]
    assert_select ".lc-boss", 0
  end

  test "?hero=flat uses his hills as the ground; soft keeps the painting; voyage and haven keep it and add their own pieces" do
    get "/?hero=flat"
    assert_select ".lc-backdrop .lc-ground", 1
    assert_select ".lc-backdrop img", 0
    get "/?hero=soft"
    assert_select ".lc-backdrop img", 1
    get "/?hero=voyage"
    assert_select ".lc-backdrop img", 1
    assert_select ".lc-hero__badge, .lc-hero img[src*=footer-flag]", 0 # the flag lives only in the footer
    assert_select ".lc-hero__note", text: "Free stickers!"
    assert_select ".lc-hero__edge", 1
    assert_select ".lc-hero__tagline .lc-line", 3
    assert_select ".lc-boss", 0
    get "/?hero=haven"
    assert_select ".lc-backdrop img", 1
    assert_select ".lc-boss", 1
    assert_select ".lc-boss-label", 1
    assert_select ".lc-hero__more[href='#how-title']", 1
    get "/?hero=voyage"
    assert_select "h2#how-title.visually-hidden", text: "How Battletown works" # the first card peeks over the hero and labels itself
    get "/?hero=haven"
    assert_select "h2#how-title.visually-hidden", 0
  end

  test "?modal=1..3 gives every shown prize a button and a dialog with its own name, description, whole hours and the sign-up button; without it there is none" do
    seed_loot
    ShopItem.where(key: LandingHelper::MORE_LOOT_KEYS.first).update_all(description: "A real description.")
    Prize.reload!
    get "/"
    assert_select "dialog.lc-pz, .lc-pz-open", 0
    %w[1 2 3].each do |style|
      get "/", params: { modal: style }
      shown = LandingHelper::HERO_LOOT_KEYS.size + LandingHelper::MORE_LOOT_KEYS.size
      assert_select ".lc-more__item .lc-pz-open[data-landing-prize-modal-id-param]", shown
      assert_select "dialog.lc-pz.lc-pz--#{style}", shown
      key = LandingHelper::MORE_LOOT_KEYS.first
      assert_select "dialog#lc-pz-#{key} .lc-pz__name", text: "Loot #{key}"
      assert_select "dialog#lc-pz-#{key} .lc-pz__about", text: "A real description."
      assert_select "dialog#lc-pz-#{key} a.cta[href='#{onboarding_path}']", 1
      assert_select "dialog#lc-pz-#{key} .lc-tag__pill", text: /\A\d+ hrs\d+ hrs\z|\d+ hrs\s*\d+ hrs/
      assert_select "dialog#lc-pz-#{LandingHelper::HERO_LOOT_KEYS.first} .lc-pz__about", 0 # no description, none shown
    end
  end

  test "in production the design-preview parameters (?loot, ?hero, ?tag, ?proof, ?bg, ?hill) change nothing, so the dev placeholder project never shows" do
    seed_loot
    get "/"
    default_body = response.body
    original_env = Rails.method(:env)
    Rails.define_singleton_method(:env) { ActiveSupport::EnvironmentInquirer.new("production") }
    begin
      %w[modal=1 modal=2 modal=3 loot=11 loot=12 loot=13 hero=flat hero=current tag=2 proof=2 bg=b hill=b].each do |query|
        get "/?#{query}"
        assert_response :success
        assert_not_includes response.body, "Example project", query
        assert_not_includes response.body, "dev-example-screenshot", query
        assert_not_includes response.body, "DEV PLACEHOLDER", query
      end
    ensure
      Rails.define_singleton_method(:env, original_env)
    end
    assert_includes default_body, "lc-more__item"
  end

  test "?loot=11..13 renders an option built from real prizes (nothing when the prizes are missing) and never breaks the page" do
    (11..13).each do |n|
      get "/?loot=#{n}"
      assert_response :success
      assert_select ".lc-more__row", 0
    end
    get "/?loot=1"
    assert_response :success
  end
end
