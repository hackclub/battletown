require "application_system_test_case"
require_relative "../support/shop_helper"

# The Armoury's item pop-up in a real browser. (Request tests cover the markup: test/integration/shop_test.rb.)
class ShopItemPopupSystemTest < ApplicationSystemTestCase
  include ShopTestHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    give_coins(@user, 40)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
    visit root_path
    page.execute_script(<<~JS)
      const form = document.createElement("form")
      form.method = "post"
      form.action = "/auth/hack_club"
      const token = document.createElement("input")
      token.type = "hidden"
      token.name = "authenticity_token"
      token.value = document.querySelector("meta[name=csrf-token]")?.content || ""
      form.append(token)
      document.body.append(form)
      form.submit()
    JS
    assert_current_path dashboard_path
    visit shop_path
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  test "clicking a card opens its pop-up with the details, and the page does not navigate" do
    assert_no_selector "dialog[open]"
    find(".shop-item", text: "8BitDo Ultimate 2C").click
    assert_selector "dialog#shop-item-keychain-dialog[open]"
    assert_current_path shop_path
    within "dialog[open]" do
      assert_selector "h2", text: "8BitDo Ultimate 2C"
      assert_text "Hall effect controller"
      assert_text "Posted to you"
      assert_link "Get this", href: shop_item_path("keychain")
      assert_no_text(/locked/i)
    end
  end

  test "clicking a card you cannot afford yet opens it too, through the disabled button" do
    button = find(".shop-item", text: "8BitDo Pro 2").find("button[disabled]")
    page.driver.browser.action.move_to(button.native).click.perform # a real pointer click at the button: it lets the click through to the card
    within "dialog[open]" do
      assert_selector "h2", text: "8BitDo Pro 2"
      assert_button "Need 10 coins more", disabled: true
    end
  end

  test "Escape, the close button and a click on the backdrop each close it, and focus goes back to the card's link" do
    link = find(".shop-item__open", text: "8BitDo Ultimate 2C")

    link.click
    assert_selector "dialog[open]"
    page.send_keys :escape
    assert_no_selector "dialog[open]"
    assert_equal "shop-item__open", page.evaluate_script("document.activeElement.className")

    link.click
    find("dialog[open] .shop-sheet__close").click
    assert_no_selector "dialog[open]"

    link.click
    page.execute_script("document.querySelector('dialog[open]').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); document.querySelector('dialog[open]').click()")
    assert_no_selector "dialog[open]"
  end

  test "the page behind does not scroll while it is open, and Tab stays inside" do
    find(".shop-item__open", text: "8BitDo Ultimate 2C").click
    assert_equal "hidden", page.evaluate_script("getComputedStyle(document.documentElement).overflow")
    assert page.evaluate_script("document.querySelector('dialog[open]').matches(':modal')")
    page.send_keys :tab, :tab, :tab, :tab, :tab, :tab
    assert page.evaluate_script("!!document.activeElement.closest('dialog[open]')")
  end

  test "a shift-click or a middle click is left to the browser: the link is not intercepted and no pop-up opens" do
    prevented = page.evaluate_script(<<~JS)
      (() => {
        const link = document.querySelector(".shop-item__open")
        const results = [ { shiftKey: true, button: 0 }, { button: 1 }, { ctrlKey: true, button: 0 }, { metaKey: true, button: 0 } ].map((init) => {
          const event = new MouseEvent("click", { bubbles: true, cancelable: true, ...init })
          link.addEventListener("click", (e) => e.preventDefault(), { once: true }) // keep this page: only ask whether the pop-up's handler stepped in first
          link.dispatchEvent(event)
          return document.querySelector("dialog[open]") !== null
        })
        return results
      })()
    JS
    assert_equal [ false, false, false, false ], prevented
  end
end
