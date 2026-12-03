require "test_helper"
require_relative "../support/shop_helper"

class ShopTest < ActionDispatch::IntegrationTest
  include ShopTestHelper

  setup do
    OmniAuth.config.test_mode = true
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @user = users(:onboarded)
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def place_order(prize_key: "tshirt", key: SecureRandom.hex(8))
    post_order_as @user, prize_key: prize_key, key: key
  end

  test "the confirm page sends the price it showed, and an order placed at a price that has since changed is refused" do
    verified!(@user)
    give_coins(@user, 500)
    sign_in_as @user
    get shop_item_path("tshirt")
    assert_response :success
    assert_select "form#order-form input[name=expected_coins][value='50']"
    key = css_select("form#order-form input[name=idempotency_key]").first["value"]

    ShopItem.find_by!(key: "tshirt").update!(coins: 90)
    assert_no_difference -> { Order.count } do
      post_order_as @user, prize_key: "tshirt", key: key, expected_coins: "50"
    end
    assert_redirected_to shop_item_path("tshirt", draft: key)
    follow_redirect!
    assert_match(/price changed/i, response.body)
    assert_includes response.body, "90"
    assert_equal 500, Coins::Balance.total(@user)

    assert_difference -> { Order.count }, 1 do
      post_order_as @user, prize_key: "tshirt", key: key, expected_coins: "90"
    end
    assert_equal 410, Coins::Balance.total(@user)
  end

  test "the free sticker's page has the Armoury's top row and the item pop-up's sheet, with the address step and the buttons beside it" do
    give_coins(@user, 120)
    unlock_sticker!(@user)
    sign_in_as @user
    get new_shop_sticker_path
    assert_response :success
    assert_select ".shop-hud a.shop-hud__back[href='#{shop_path}']", 1
    assert_select ".shop-hud div.stage__coins .item-tag__price", text: /\A\s*120\s*coins\s*\z/
    assert_select ".shop-hud details.account-menu--gear", 1
    assert_select ".shop-hud h1", text: "Claim your free Battletown sticker?", count: 1
    assert_select ".page-header", 0
    assert_select ".sticker-claim .item-sheet .item-sheet__stage .sticker-art img", 3, "no photo for the sticker here: the three welcome stickers stand on the stage"
    assert_select ".sticker-claim .item-sheet > .item-tag h2.item-tag__name", text: "Free Battletown sticker"
    assert_select ".sticker-claim .item-tag__price", text: /no coins/
    assert_select ".sticker-claim .shop-sheet__delivery", text: "Posted to you"
    assert_select ".sticker-claim__side[data-controller=ship-to-picker] #address-step"
    assert_select ".sticker-claim__side form#sticker-form a.btn", text: "Not now"
  end

  test "the free sticker's claim button is off until an address is chosen, and the page says why, as an order does" do
    unlock_sticker!(@user)
    sign_in_as @user
    get new_shop_sticker_path
    assert_select "form#sticker-form p#sticker-reason[data-ship-to-picker-target=reason]", text: /Choose an address under .Ship to. first/
    assert_select "form#sticker-form button[type=submit][disabled][data-ship-to-picker-target=submit][aria-describedby=sticker-reason]", text: "Claim your free sticker"
  end

  # --- access ---

  test "the Armoury has no site header and no Your orders button: its top row is the dashboard's coin tag, its name and the gear menu" do
    sign_in_as @user
    get shop_path
    assert_response :success
    assert_select ".site-header", 0
    assert_select ".page-header", 0
    assert_select "a.btn[href='#{orders_path}']", 0
    assert_select ".shop-hud div.stage__coins", 1
    assert_select ".shop-hud a.shop-hud__back[href='#{dashboard_path}'][aria-label='Back to dashboard'] svg", 1
    assert_select ".shop-hud h1", text: "Change goal", count: 1
    assert_select ".shop-hud details.account-menu--gear", 1
    assert_select ".account-menu a[href='#{orders_path}']", 0, "no order yet, so no Your orders in the menu"
  end

  test "the coin tag on the Armoury is the whole balance, with the coin, and plain information" do
    give_coins(@user, 120)
    sign_in_as @user
    get shop_path
    assert_select ".shop-hud div.stage__coins .item-tag__price", text: /\A\s*120\s*coins\s*\z/
    assert_select ".shop-hud div.stage__coins .item-tag__coin", 1
    assert_select ".shop-hud div.stage__coins .visually-hidden", text: /You have/
  end

  # --- the item pop-up ---

  test "each Armoury tile links to its item page and carries a pop-up with the details" do
    give_coins(@user, 40)
    sign_in_as @user
    get shop_path
    assert_response :success
    assert_select "ul.shelf li.shelf-item", Prize.paid.size
    assert_select "dialog.modal--item", Prize.paid.size
    assert_select "li.shelf-item a.shelf-item__open[data-shop-item-dialog-param='shop-item-keychain-dialog'][href='#{shop_item_path('keychain')}']", text: /8BitDo Ultimate 2C/
    assert_select "dialog#shop-item-keychain-dialog"
    assert_select "li.shelf-item .item-tag__name", text: "8BitDo Ultimate 2C"
    assert_select "li.shelf-item .item-tag__price", text: /\A\s*30\s*coins\s*\z/
    assert_select "li.shelf-item img.item-tag__coin[src*='battlecoin']", Prize.paid.size
    assert_select "li.shelf-item .btn, li.shelf-item .shop-item__description", 0, "the tile is the picture and the tag; the details and the buttons are in the pop-up"
    assert_select "dialog.modal--item[aria-labelledby='shop-item-keychain-title']", 1 do
      assert_select "h2#shop-item-keychain-title", text: "8BitDo Ultimate 2C"
      assert_select ".shop-sheet__description", text: /Hall effect controller/
      assert_select ".item-tag__price", text: /\A\s*30\s*coins\s*\z/
      assert_select ".shop-sheet__price progress.progress__bar[value='30'][max='30']"
      assert_select ".shop-sheet__price", text: /Enough/
      assert_select ".shop-sheet__price", text: /left/, count: 0
      assert_select ".shop-sheet__price progress[aria-describedby]", 0
      assert_select ".shop-sheet__delivery", text: "Posted to you"
      assert_select "a.btn--primary[href='#{shop_item_path('keychain')}']", text: "Redeem"
      assert_select "button[data-action='modal#close'][aria-label='Close']"
    end
  end

  test "the pop-up says the coding time still needed for the coins you lack" do
    give_coins(@user, 10)
    sign_in_as @user
    get shop_path
    left = [ Prize.hours_for(Prize.find("tshirt").coins - 10).round, 1 ].max
    assert_select "dialog[aria-labelledby='shop-item-tshirt-title'] .shop-sheet__price" do
      assert_select ".progress__text#shop-item-tshirt-hours", text: "about #{left} #{'hour'.pluralize(left)} left"
      assert_select "progress[aria-describedby='shop-item-tshirt-hours']", 1
    end
  end

  test "the pop-up of an item you cannot afford yet has one button, Set as goal, and says how many coins are missing in its details" do
    @user.update!(prize_key: "keychain")
    give_coins(@user, 10)
    sign_in_as @user
    get shop_path
    assert_select "dialog[aria-labelledby='shop-item-tshirt-title']" do
      assert_select ".shop-sheet__actions .btn", 1
      assert_select ".shop-sheet__actions form[action='#{shop_goal_path}'] button.btn--primary", text: "Set as goal"
      assert_select ".shop-sheet__price progress.progress__bar[value='10']"
      assert_select ".shop-sheet__coins", text: %r{10 / 50}
      assert_select "a.btn--primary", 0
      assert_select "button[disabled]", 0
      assert_no_match(/Need \d+ coins? more|Work toward this/, css_select(".shop-sheet__actions").text)
    end
  end

  test "an item you can afford has one button, Redeem, whether or not it is your goal" do
    give_coins(@user, 40)
    sign_in_as @user
    get shop_path
    assert_select "dialog[aria-labelledby='shop-item-keychain-title'] .shop-sheet__actions .btn", 1
    assert_select "dialog[aria-labelledby='shop-item-keychain-title'] a.btn--primary[href='#{shop_item_path('keychain')}']", text: "Redeem"
    assert_select "dialog[aria-labelledby='shop-item-keychain-title'] form", 0

    @user.update!(prize_key: "keychain")
    get shop_path
    assert_select "dialog[aria-labelledby='shop-item-keychain-title'] .shop-sheet__actions .btn", 1
    assert_select "dialog[aria-labelledby='shop-item-keychain-title'] a.btn--primary", text: "Redeem"
  end

  test "your goal shows as one quiet Your goal button until you can afford it, then it is Redeem" do
    @user.update!(prize_key: "tshirt")
    give_coins(@user, 10)
    sign_in_as @user
    get shop_path
    assert_select "dialog[aria-labelledby='shop-item-tshirt-title'] .shop-sheet__actions .btn", 1
    assert_select "dialog[aria-labelledby='shop-item-tshirt-title'] button[disabled]", text: "Your goal"
    assert_select "dialog[aria-labelledby='shop-item-tshirt-title'] form", 0

    give_coins(@user, 40)
    get shop_path
    assert_select "dialog[aria-labelledby='shop-item-tshirt-title'] .shop-sheet__actions .btn", 1
    assert_select "dialog[aria-labelledby='shop-item-tshirt-title'] a.btn--primary[href='#{shop_item_path('tshirt')}']", text: "Redeem"
  end

  test "the pop-up never says locked for an unverified player, who can still open and pick" do
    give_coins(@user, 500)
    assert_not_equal :ready, @user.spend_state
    sign_in_as @user
    get shop_path
    assert_select "dialog.modal--item" do
      assert_select "a.btn--primary", text: "Redeem"
    end
    assert_select "dialog.modal--item", text: /lock/i, count: 0
  end

  test "the pop-up's Set as goal saves the goal in place (never the onboarding prize step), and your current goal shows as your goal instead" do
    @user.update!(prize_key: "keychain")
    sign_in_as @user
    get shop_path
    assert_select "dialog[aria-labelledby='shop-item-keychain-title']" do
      assert_select "button[disabled]", text: "Your goal"
      assert_select "form[action='#{shop_goal_path}']", 0
    end
    assert_select "dialog[aria-labelledby='shop-item-tshirt-title'] form[action='#{shop_goal_path}'][method='post']" do
      assert_select "input[name='_method'][value='patch']"
      assert_select "input[name='stay']", 0
      assert_select "input[name='prize_key'][value='tshirt']"
    end
  end

  test "Set as goal saves the prize and sends an onboarded player to the dashboard, which shows the notice, with no trip through onboarding" do
    @user.update!(prize_key: "keychain")
    sign_in_as @user
    patch shop_goal_path, params: { prize_key: "tshirt" }
    assert_redirected_to dashboard_path
    assert_equal "tshirt", @user.reload.prize_key
    assert_equal "#{Prize.find('tshirt').name} is your goal now.", flash[:notice]
    follow_redirect!
    assert_select ".flash--notice", text: /#{Regexp.escape(Prize.find('tshirt').name)} is your goal now\./
  end

  test "Set as goal refuses a prize that does not exist and keeps the old goal" do
    @user.update!(prize_key: "keychain")
    sign_in_as @user
    patch shop_goal_path, params: { prize_key: "no_such_thing" }
    assert_redirected_to shop_path
    assert_equal "keychain", @user.reload.prize_key
    assert flash[:alert].present?
  end

  test "Set as goal needs a signed-in player" do
    patch shop_goal_path, params: { prize_key: "tshirt" }
    assert_redirected_to root_path
  end

  test "signed-out visitors are sent home from every shop route" do
    get shop_path
    assert_redirected_to root_path
    get shop_item_path("tshirt")
    assert_redirected_to root_path
    get_orders_list
    assert_redirected_to root_path
    post orders_path, params: { prize_key: "tshirt", idempotency_key: "x" }
    assert_redirected_to root_path
    post shop_sticker_path
    assert_redirected_to root_path
    assert_equal 0, Order.count
  end

  test "users who have not finished onboarding are sent to onboarding" do
    sign_in_as users(:new_user)
    [ shop_path, orders_path, shop_item_path("tshirt") ].each do |path|
      get path
      assert_redirected_to onboarding_path
    end
  end

  test "shop paths are not swallowed by the referral catch-all" do
    assert_equal({ controller: "shop", action: "index" }, Rails.application.routes.recognize_path("/shop"))
    assert_equal({ controller: "orders", action: "index" }, Rails.application.routes.recognize_path("/shop/orders"))
  end

  test "the footer has an Armoury link for onboarded users only" do
    sign_in_as @user
    get settings_path # the Armoury and the dashboard have no footer links: their gear menu has them
    assert_select "nav[aria-label='Your account'] a[href='/shop']", text: "Armoury"
    delete logout_path
    sign_in_as users(:new_user)
    get settings_path
    follow_redirect! while response.redirect?
    assert_select "a[href='/shop']", 0, "someone still onboarding has no Armoury yet"
  end

  test "the page is called the Armoury in the tab title and the heading, while the URL stays /shop" do
    sign_in_as @user
    get "/shop"
    assert_response :success
    assert_select "title", text: "Armoury - Battletown", count: 1
    assert_select "h1", text: "Change goal", count: 1
    assert_select ".page-header .eyebrow", 0, "no eyebrow or lead sentence on the Armoury any more"
    assert_select ".shop-balance, .shop-sticker", 0
  end

  test "the armoury wording shows up on the pages around it" do
    sign_in_as @user
    get_orders_list
    assert_select ".empty a[href='#{shop_path}'][data-turbo-frame=_top]", text: "Browse the armoury"
    unlock_sticker!(@user)
    get new_shop_sticker_path
    assert_select ".shop-hud a.shop-hud__back[href='#{shop_path}'][aria-label='Back to the armoury'] svg", 1

    verified!(@user)
    give_coins(@user, 500)
    get shop_item_path("tshirt")
    assert_select ".shop-back a[href='#{shop_path}']", text: "Back to the armoury"
    order = buy(@user, "keychain", address: true)
    get order_path(order)
    assert_select ".page-header .eyebrow", text: "Battletown armoury"
  end

  test "the dashboard prize box points at the armoury, for a paid prize and for a free one" do
    @user.update_columns(prize_key: "tshirt")
    sign_in_as @user
    get dashboard_path
    assert_select ".stage__prize .visually-hidden", text: /Open its details\./
    @user.update_columns(prize_key: "signup_sticker")
    get dashboard_path
    assert_select ".stage__prize .visually-hidden", text: /free\. Open the armoury\./
  end

  # --- the locked state ---

  test "an unverified user sees their coins, a friendly note and the verify link, and cannot buy" do
    give_coins(@user, 120)
    sign_in_as @user
    get shop_path
    assert_response :success
    assert_select ".shop-hud .item-tag__price", text: /\A\s*120\s*coins\s*\z/
    assert_select ".shop-balance, #coin-total, #coin-spendable, #shop-verify-note", 0, "the Armoury itself shows no balance panel and no note"
    assert_select ".shelf-item", Prize.paid.size
    assert_select ".shelf-item button", 0
    assert_select "button", text: /Locked until you verify/, count: 0

    # The item page opens like any player's, with the verify note and a disabled order button; the order itself is refused.
    get shop_item_path("tshirt")
    assert_response :success
    assert_select "#shop-verify-note .verify-line", text: /Coins locked until you verify your identity/
    assert_select "#shop-verify-note a[href='https://auth.hackclub.com'][target=_blank][rel~=noopener]", 1
    assert_select "#shop-verify-note .badge", 0, "one line, no badge and no explanation"
    assert_select "button[type=submit][disabled]", text: /Place order/
    assert_no_difference "Order.count" do
      post orders_path, params: { prize_key: "tshirt", idempotency_key: SecureRandom.hex(8), expected_coins: Prize.find("tshirt").coins }
    end
    assert_redirected_to shop_path
    assert_match(/verify your identity with Hack Club/, flash[:alert])

    place_order
    assert_redirected_to shop_path
    assert_equal 0, Order.count
    assert_equal 120, Coins::Balance.total(@user)
  end

  test "a verified player's confirm page says what they have and what is left, with no verify note" do
    verified!(@user)
    give_coins(@user, 120)
    sign_in_as @user
    get shop_item_path("tshirt")
    assert_select ".shop-sums div:nth-child(2) dd", text: "120 coins", count: 1
    assert_select "#confirm-after", text: "70 coins"
    assert_select "#shop-verify-note", 0
  end

  test "a pending verification says it is being reviewed instead of linking" do
    give_coins(@user, 120)
    @user.update_columns(verification_status: "pending")
    sign_in_as @user
    get shop_item_path("tshirt")
    assert_select "#shop-verify-note", /Locked while Hack Club checks your identity/
    assert_select "#shop-verify-note a", count: 0
  end

  # --- the grid ---

  test "a verified user sees the shelf priced in coins, and the item's actions only in its pop-up" do
    verified!(@user)
    give_coins(@user, 40)
    sign_in_as @user
    get shop_path
    assert_select ".shop-hud .item-tag__price", text: /\A\s*40\s*coins\s*\z/
    assert_select ".item-tag__name", text: "8BitDo Pro 2"
    assert_select ".item-tag__price", text: /\A\s*50\s*coins\s*\z/
    assert_select ".item-tag__price", text: /\A\s*10\s*coins\s*\z/
    assert_select ".shop-tier", 0, "the plain shop tier is not worth a label on every tile"
    assert_select ".shelf-item a", Prize.paid.size, "each tile is exactly one link"
    assert_select ".shelf-item a[href='#{shop_item_path('tshirt')}']", 1
    assert_select ".shelf-item button, .shelf-item form", 0
  end

  test "each tile shows its photo or emoji, the coin, the name and the price" do
    verified!(@user)
    give_coins(@user, 45)
    sign_in_as @user
    get shop_path
    assert_select ".shelf-item", Prize.paid.size
    assert_select ".shelf-item .shelf-item__stage .shelf-item__panel", Prize.paid.size
    assert_select ".shelf-item .item-tag__coin", Prize.paid.size
    assert_select ".shelf-item .item-tag__name", Prize.paid.size
    assert_select ".shelf-item .item-tag__price", Prize.paid.size
    assert_select "#shop-verify-note", 0
  end

  test "an unverified player can change their prize from the plan editor" do
    sign_in_as @user
    patch onboarding_step_path("prize"), params: { user: { prize_key: "keychain" }, stay: "schedule" }
    assert_equal "keychain", @user.reload.prize_key
  end

  test "the locked state leaves the tiles and the free sticker open (the words are on the confirm page)" do
    give_coins(@user, 120)
    sign_in_as @user
    get shop_path
    assert_select ".shop-balance, #shop-verify-note", 0
    assert_select ".shelf-item a.shelf-item__open", Prize.paid.size
    unlock_sticker!(@user)
    get dashboard_path # the free sticker is a pop-up there (once unlocked), open to someone who is not verified yet
    assert_select "dialog.modal--sticker a[href='#{new_shop_sticker_path}']", text: "Claim it"
  end

  test "the shop pages never show a dollar amount" do
    verified!(@user)
    give_coins(@user, 120)
    sign_in_as @user
    place_order
    [ shop_path, shop_item_path("keychain") ].each do |path|
      get path
      assert_response :success
      assert_no_match(/\$|\bUSD\b|dollar/i, css_select("main").text, "#{path} must price things in coins only")
    end
    get_orders_list
    assert_response :success
    assert_no_match(/\$|\bUSD\b|dollar/i, css_select("turbo-frame#orders").text, "the orders pop-up must price things in coins only")
  end

  test "plural-safe copy: one coin short shows 49 of 50" do
    verified!(@user)
    give_coins(@user, 49)
    sign_in_as @user
    get shop_path
    assert_select "dialog[aria-labelledby='shop-item-tshirt-title'] .shop-sheet__coins", text: %r{49 / 50}
  end

  test "the page has no inline styles or scripts" do
    sign_in_as @user
    get shop_path
    assert_select "[style]", 0
    assert_select "script:not([src]):not([nonce])", 0
  end

  # --- buying ---

  test "confirmation shows the price, the balance afterwards and the delivery note" do
    verified!(@user)
    give_coins(@user, 80)
    sign_in_as @user
    get shop_item_path("tshirt")
    assert_response :success
    assert_select "h1", /8BitDo Pro 2/
    assert_select "#confirm-price", text: "50 coins"
    assert_select "#confirm-after", text: "30 coins"
    assert_select ".shop-sums__after--low", 0, "a healthy balance is not shown as a warning"
    assert_select ".address-step", /Ship to/
    assert_select ".address-step turbo-frame#address-card[loading=lazy]", 1
    assert_select ".shop-note", /cancel the order from Your orders on your dashboard/
    assert_select "form[action='#{orders_path}'] input[name=idempotency_key][type=hidden]", 1
    assert_select "form[action='#{orders_path}'] input[name=prize_key][value=tshirt]", 1
    assert_select "form[action='#{orders_path}'] button[type=submit]", text: /Place order for 50 coins/
  end

  test "spending every coin is the one time the balance after is emphasised" do
    verified!(@user)
    give_coins(@user, 50)
    sign_in_as @user
    get shop_item_path("tshirt")
    assert_select "#confirm-after", text: "0 coins"
    assert_select ".shop-sums__after--low #confirm-after", 1
  end

  test "the place-order button says, in words next to it, why it is off, and points at that text" do
    verified!(@user)
    give_coins(@user, 80)
    sign_in_as @user
    get shop_item_path("tshirt")
    assert_select "form#order-form p#order-reason", text: /Choose an address under .Ship to. first/
    assert_select "form#order-form button[type=submit][disabled][aria-describedby~='order-reason']", text: /Place order for 50 coins/
    assert_select "#order-reason:not([hidden])", 1
  end

  test "each confirmation page makes its own server-side key" do
    verified!(@user)
    give_coins(@user, 80)
    sign_in_as @user
    get shop_item_path("tshirt")
    one = css_select("input[name=idempotency_key]").first["value"]
    get shop_item_path("tshirt")
    two = css_select("input[name=idempotency_key]").first["value"]
    assert_match(/\A\h{32}\z/, one)
    assert_not_equal one, two
  end

  test "confirming an item you cannot afford, a free item or an unknown one goes nowhere" do
    verified!(@user)
    give_coins(@user, 20)
    sign_in_as @user
    get shop_item_path("tshirt")
    assert_redirected_to shop_path
    get shop_item_path("signup_sticker")
    assert_response :not_found
    get shop_item_path("nope")
    assert_response :not_found
  end

  test "placing an order spends the coins, lists the order and shows the new balance" do
    verified!(@user)
    give_coins(@user, 80)
    sign_in_as @user
    get shop_item_path("tshirt")
    key = css_select("input[name=idempotency_key]").first["value"]
    post_order_as @user, key: key
    assert_redirected_to order_path(Order.last)
    follow_redirect!
    assert_select ".flash--notice", /Order placed/
    assert_select "h1", /8BitDo Pro 2/
    assert_select ".shop-status--requested", text: "Requested"
    assert_select ".shop-note", /The team will post it to the address you chose/
    get_orders_list
    assert_select ".shop-order", 1
    assert_select ".shop-order__name", /8BitDo Pro 2/
    assert_select ".orders-frame__coins strong", text: "30 coins"
    assert_equal 30, Coins::Balance.total(@user)
  end

  test "submitting the same confirmation twice makes one order" do
    verified!(@user)
    give_coins(@user, 120)
    sign_in_as @user
    2.times { place_order(key: "same-key-123456") }
    assert_redirected_to order_path(Order.last)
    assert_equal 1, Order.count
    assert_equal 70, Coins::Balance.total(@user)
  end

  test "a forged or odd order submission is refused politely and writes nothing" do
    verified!(@user)
    give_coins(@user, 500)
    sign_in_as @user
    place_order(prize_key: "signup_sticker")
    assert_redirected_to shop_path
    assert_match(/claim it from the armoury/, flash[:alert])
    place_order(prize_key: "nope")
    assert_redirected_to shop_path
    post orders_path, params: { prize_key: [ "tshirt" ], idempotency_key: { a: 1 } }
    assert_redirected_to shop_path
    post orders_path, params: { prize_key: "tshirt" }
    assert_redirected_to shop_path
    assert_equal 0, Order.count
    assert_equal 500, Coins::Balance.total(@user)
  end

  test "a price sent by the browser is ignored" do
    verified!(@user)
    give_coins(@user, 100)
    sign_in_as @user
    post_order_as @user, key: "price-test-123", coins: 1
    assert_equal 50, Order.last.coins
    assert_equal 50, Coins::Balance.total(@user)
  end

  # --- cancelling ---

  test "cancelling a requested order from the orders pop-up refunds it and the list says so, in the pop-up" do
    verified!(@user)
    give_coins(@user, 80)
    sign_in_as @user
    place_order
    order = Order.last
    get_orders_list
    assert_select "#order-#{order.id} form[action='#{cancel_order_path(order)}'] button", text: "Cancel order"
    patch cancel_order_path(order), headers: OrdersList::FRAME_HEADERS
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select "turbo-frame#orders", 1
    assert_select "turbo-frame#orders .orders-frame__result[role=status][tabindex='-1']", /coins are back/
    assert_select "turbo-frame#orders .orders-frame__result[data-modal-target=changed]", 1, "marks the page behind as out of date: it is refreshed when the pop-up closes"
    assert_no_match(/coins are back/, flash[:notice].to_s, "no toast for later: the pop-up says it itself")
    assert_select "footer, a.skip-link", 0, "the frame's content only"
    assert_select "#order-#{order.id} .shop-status--cancelled", text: "Cancelled"
    assert_select "#order-#{order.id}", text: /coins refunded/
    assert_select "#order-#{order.id} button", count: 0
    assert_equal 80, Coins::Balance.total(@user)
    patch cancel_order_path(order), headers: OrdersList::FRAME_HEADERS
    assert_equal 80, Coins::Balance.total(@user)
  end

  test "a cancel that does not come from the pop-up goes to the pop-up on the dashboard with the flash" do
    verified!(@user)
    give_coins(@user, 80)
    sign_in_as @user
    place_order
    patch cancel_order_path(Order.last)
    assert_redirected_to your_orders_path
    assert_match(/coins are back/, flash[:notice])
    assert_equal 80, Coins::Balance.total(@user)
  end

  test "a fulfilled order has no cancel button and cannot be cancelled" do
    verified!(@user)
    give_coins(@user, 80)
    sign_in_as @user
    place_order
    order = Order.last
    order.update_columns(status: "fulfilled", fulfilled_at: Time.current)
    get_orders_list
    assert_select "#order-#{order.id} .shop-status--fulfilled", text: "Fulfilled"
    assert_select "#order-#{order.id} button", count: 0
    patch cancel_order_path(order), headers: OrdersList::FRAME_HEADERS
    assert_response :unprocessable_content
    assert_select "turbo-frame#orders .orders-frame__result.alert[role=alert]", /can't be cancelled/
    assert_select "[data-modal-target=changed]", 0, "nothing changed, so the page behind is left alone"
    assert_select "#order-#{order.id} .shop-status--fulfilled", text: "Fulfilled"
    patch cancel_order_path(order)
    assert_redirected_to your_orders_path
    assert_match(/can't be cancelled/, flash[:alert])
    assert_equal 30, Coins::Balance.total(@user)
  end

  test "another user's order is a 404 to cancel and never appears in the list" do
    other = users(:new_user)
    verified!(other)
    give_coins(other, 100)
    theirs = buy(other, "tshirt")
    sign_in_as @user
    get_orders_list
    assert_select ".shop-order", 0
    patch cancel_order_path(theirs)
    assert_response :not_found
    assert_predicate theirs.reload, :requested?
    assert_equal 50, Coins::Balance.total(other)
  end

  # --- the free sticker ---

  test "the free sticker can be claimed once, unverified, and the card goes away" do
    unlock_sticker!(@user)
    sign_in_as @user
    get dashboard_path
    assert_select "dialog.modal--sticker h2", text: "Claim your free sticker"
    claim_sticker_as @user
    assert_redirected_to dashboard_path
    assert_match(/Sticker claimed/, flash[:notice])
    follow_redirect!
    assert_select "dialog.modal--sticker", 0
    get_orders_list
    assert_select ".shop-order__name", /sticker/i
    assert_select ".shop-order__meta", /Free/
    assert_select ".shop-order button", count: 0, text: "Cancel order"
    get dashboard_path
    assert_select "dialog.modal--sticker", 0
    post shop_sticker_path
    assert_redirected_to shop_path
    assert_match(/already claimed/, flash[:alert])
    assert_equal 1, Order.where(user: @user, kind: "signup_sticker").count
  end

  test "an empty orders page invites you to the shop" do
    sign_in_as @user
    get_orders_list
    assert_select ".empty h3", text: "No orders yet"
    assert_select ".empty a[href='#{shop_path}']", text: "Browse the armoury"
  end

  test "every status is a word in a badge, not a colour alone" do
    verified!(@user)
    give_coins(@user, 200)
    sign_in_as @user
    requested = buy(@user, "keychain")
    fulfilled = buy(@user, "poster")
    fulfilled.update_columns(status: "fulfilled", fulfilled_at: Time.current)
    cancelled = buy(@user, "sticker_pack")
    Orders::Cancel.call(order: cancelled, by: @user)
    get_orders_list
    assert_select "#order-#{requested.id} .badge.badge--warning", text: "Requested"
    assert_select "#order-#{fulfilled.id} .badge.badge--success", text: "Fulfilled"
    assert_select "#order-#{cancelled.id} .badge.badge--muted", text: "Cancelled"
    assert_select "#order-#{requested.id} button", text: "Cancel order"
  end

  test "no address field exists anywhere in the shop flow" do
    verified!(@user)
    give_coins(@user, 80)
    sign_in_as @user
    [ shop_path, shop_item_path("tshirt") ].each do |path|
      get path
      assert_select "input[name*=address], textarea, input[type=tel], input[name*=phone]", 0
    end
    get_orders_list
    assert_select "input[name*=address], textarea, input[type=tel], input[name*=phone]", 0
  end

  test "a player who can spend gets a hold button that carries the order form, and a posted item loads its address into the pop-up" do
    give_coins(@user, 80)
    verified!(@user)
    sign_in_as @user
    get shop_path
    assert_select "dialog#shop-item-keychain-dialog .redeem" do
      assert_select "button.redeem__button[aria-label*='Hold to redeem']", text: "Redeem"
      assert_select "form#shop-redeem-keychain[action='#{orders_path}'] input[name=prize_key][value=keychain]"
      assert_select "form#shop-redeem-keychain input[name=expected_coins][value='30']"
      assert_select "form#shop-redeem-keychain input[name=idempotency_key][value]"
      assert_select "turbo-frame#address-card-keychain[loading=lazy]"
    end
    assert_select "dialog a.btn--primary[href='#{shop_item_path('keychain')}']", 0
    url = css_select("dialog#shop-item-keychain-dialog .redeem").first["data-hold-redeem-explosion-url-value"]
    assert_match %r{\A/assets/redeem-explosion-[0-9a-f]+\.mp3\z}, url
    get url
    assert_response :success
    assert_match "audio", response.media_type
  end

  test "an unverified player gets Redeem as a link to the order page" do
    give_coins(@user, 80)
    sign_in_as @user
    get shop_path
    assert_select "dialog#shop-item-keychain-dialog a.btn--primary[href='#{shop_item_path('keychain')}']", text: "Redeem"
    assert_select "dialog#shop-item-keychain-dialog .redeem", 0
  end

  test "the address card for the pop-up uses its own form and frame and preselects the first address" do
    verified!(@user)
    sign_in_as @user
    key = SecureRandom.hex(16)
    offer_addresses!(@user, key)
    get shop_addresses_path(purpose: "checkout", item: "keychain", draft: key, form: "shop-redeem-keychain", frame: "address-card-keychain")
    assert_response :success
    assert_select "turbo-frame#address-card-keychain select[name=address_id][form=shop-redeem-keychain] option[selected][value=addr_one]"
    assert_select "a[href*='refresh=1']", 0 # no "Check again" under a list that loaded fine in the pop-up
    get shop_addresses_path(purpose: "checkout", item: "keychain", draft: key, form: "evil", frame: "x y")
    assert_select "turbo-frame#address-card select[form=order-form]"
    assert_select "option[selected][value=addr_one]", 1, "the page's own card starts on the primary address"

    plain = SecureRandom.hex(16) # two addresses and no primary: the pop-up still starts on the first, the page's card on none
    offer_addresses!(@user, plain, [ hca_address("addr_a"), hca_address("addr_b") ])
    get shop_addresses_path(purpose: "checkout", item: "keychain", draft: plain, form: "shop-redeem-keychain", frame: "address-card-keychain")
    assert_select "option[selected]", 1
    assert_select "option[selected][value=addr_a]", 1
    get shop_addresses_path(purpose: "checkout", item: "keychain", draft: plain, form: "evil", frame: "x y")
    assert_select "option[selected]", 0
  end

  # --- development-only coins ---

  test "the dev coins endpoint is a 404 outside development and the button is not shown" do
    sign_in_as @user
    get shop_path
    assert_select ".dev-only", 0
    post dev_coins_path
    assert_response :not_found
    assert_equal 0, Coins::Balance.total(@user)
  end
end
