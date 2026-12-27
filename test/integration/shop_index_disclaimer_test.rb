require "test_helper"
require_relative "../support/shop_helper"

# The availability promise on the armoury grid: both sentences of Shop::Options::Disclaimer::TEXT, once, as one paragraph right under the shelf.
class ShopIndexDisclaimerTest < ActionDispatch::IntegrationTest
  include ShopTestHelper

  setup do
    OmniAuth.config.test_mode = true
    user = verified!(users(:onboarded))
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
  end

  test "the two sentences are one paragraph directly under the shelf, shown once, with the text unchanged" do
    get shop_path
    assert_response :success
    assert_select "ul.shelf + p.shop-notice.shop-notice--intro", text: Shop::Options::Disclaimer::TEXT
    assert_select ".shop-notice", count: 1
    assert_select ".shop-notice br", 0
    assert_equal 2, Shop::Options::Disclaimer::TEXT.scan(/[.!?](?:\s|\z)/).size
  end
end
