require "application_system_test_case"
require_relative "../support/shop_helper"

# The Armoury's item pop-up in a real browser. (Request tests cover the markup: test/integration/shop_test.rb.)
class ShopItemPopupSystemTest < ApplicationSystemTestCase
  include ShopTestHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    give_coins(@user, 40)
    @user.update!(prize_key: "keychain")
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
    find(".shelf-item", text: /8BitDo Ultimate 2C/i).click
    assert_selector "dialog#shop-item-keychain-dialog[open]"
    assert_current_path shop_path
    within "dialog[open]" do
      assert_selector "h2", text: /8BitDo Ultimate 2C/i
      assert_text "Hall effect controller"
      assert_text "Posted to you"
      assert_link "Purchase", href: shop_item_path("keychain")
      assert_no_text(/locked/i)
    end
  end

  test "clicking a tile you cannot afford yet opens its pop-up too, with the one Set as goal button" do
    find(".shelf-item", text: /8BitDo Pro 2/i).click
    within "dialog[open]" do
      assert_selector "h2", text: /8BitDo Pro 2/i
      assert_selector ".shop-sheet__actions .btn", count: 1
      assert_button "Set as goal"
      assert_selector ".shop-sheet__price progress.progress__bar"
      assert_text %r{\d+ / \d+}
    end
  end

  test "Escape, the close button and a click on the backdrop each close it, and focus goes back to the card's link" do
    link = find(".shelf-item__open", text: /8BitDo Ultimate 2C/i)

    link.click
    assert_selector "dialog[open]"
    page.send_keys :escape
    assert_no_selector "dialog[open]"
    assert_equal "shelf-item__open", page.evaluate_script("document.activeElement.className")

    link.click
    find("dialog[open] .shop-sheet__close").click
    assert_no_selector "dialog[open]"

    link.click
    page.execute_script("document.querySelector('dialog[open]').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); document.querySelector('dialog[open]').click()")
    assert_no_selector "dialog[open]"
  end

  # Real mouse clicks at a point in the viewport, `dx` and `dy` from the top-left of the element matching `selector`.
  def click_at(selector, dx, dy)
    rect = page.evaluate_script("(() => { const r = document.querySelector(#{selector.to_json}).getBoundingClientRect(); return [r.left, r.top] })()")
    page.driver.browser.action.move_to_location((rect[0] + dx).round, (rect[1] + dy).round).click.perform
  end

  test "a click on the empty see-through space beside or above the stage closes it, but a click on the photo, tag or card does not" do
    link = find(".shelf-item__open", text: /8BitDo Ultimate 2C/i)
    sheet = "dialog[open] .item-sheet"

    # Beside the stage's trapezoid (its top-left corner is cut away), above it, and the corner of the sheet.
    [ [ 6, 40 ], [ 6, 6 ] ].each do |dx, dy|
      link.click
      assert_selector "dialog[open]"
      click_at "#{sheet}__stage", dx, dy
      assert_no_selector "dialog[open]"
    end

    link.click
    assert_selector "dialog[open]"
    %w[.item-tag .shop-sheet__description].each do |part|
      el = find("dialog[open] #{part}")
      el.click
      assert_selector "dialog[open]"
    end
    find("dialog[open] .item-sheet__image, dialog[open] .item-sheet__emoji", match: :first).click
    assert_selector "dialog[open]"
    # The trapezoid's painted foot (the bottom-left corner of the stage) is part of the pop-up.
    click_at "#{sheet}__stage", 6, page.evaluate_script("document.querySelector('#{sheet}__stage').getBoundingClientRect().height") - 6
    assert_selector "dialog[open]"
  end

  test "the page behind does not scroll while it is open, and Tab stays inside" do
    find(".shelf-item__open", text: /8BitDo Ultimate 2C/i).click
    assert_equal "hidden", page.evaluate_script("getComputedStyle(document.documentElement).overflow")
    assert page.evaluate_script("document.querySelector('dialog[open]').matches(':modal')")
    page.send_keys :tab, :tab, :tab, :tab, :tab, :tab
    assert page.evaluate_script("!!document.activeElement.closest('dialog[open]')")
  end

  test "a shift-click or a middle click is left to the browser: the link is not intercepted and no pop-up opens" do
    prevented = page.evaluate_script(<<~JS)
      (() => {
        const link = document.querySelector(".shelf-item__open")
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

  # The ring is for keyboard users: a prize that was only clicked must not wear it after the pop-up closes.
  def ring_on_opener?
    page.evaluate_script(<<~JS)
      (() => {
        const el = document.activeElement
        return !!el && el.matches(".shelf-item__open:focus-visible") && getComputedStyle(el).outlineStyle !== "none"
      })()
    JS
  end

  test "after a mouse click opens the pop-up and the close button closes it, the prize shows no focus ring" do
    find(".shelf-item", text: /8BitDo Ultimate 2C/i).click
    find("dialog[open] .shop-sheet__close").click
    assert_no_selector "dialog[open]"
    assert page.evaluate_script("document.activeElement.classList.contains('shelf-item__open')")
    assert_not ring_on_opener?
    assert_selector ".shelf-item__open[data-pointer-focus]"
  end

  test "after a mouse click opens it and Escape closes it, the keyboard ring comes back" do
    find(".shelf-item", text: /8BitDo Ultimate 2C/i).click
    page.send_keys(:escape)
    assert_no_selector "dialog[open]"
    assert_no_selector ".shelf-item__open[data-pointer-focus]"
  end

  test "opening with the keyboard and closing it gives the prize its focus ring" do
    page.execute_script("document.querySelector('.shelf-item__open').focus()")
    page.send_keys(:enter)
    assert_selector "dialog[open]"
    page.send_keys(:escape)
    assert_no_selector "dialog[open]"
    assert_no_selector ".shelf-item__open[data-pointer-focus]"
    assert ring_on_opener?
  end
end
