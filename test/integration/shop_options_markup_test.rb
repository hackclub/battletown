require "test_helper"

# Source-level guards for the player's choices UI (plans/shop-options.md, 8.4 and 11.8): the browser code never builds markup from a label, and the
# views never mark a label safe or carry inline script or style (the CSP forbids both anyway). The rendered markup is checked in the purchase and
# change tests; this keeps a later edit from reintroducing the Stardance bug (option names written with innerHTML).
class ShopOptionsMarkupTest < ActiveSupport::TestCase
  ROOT = Rails.root

  PICKER = ROOT.join("app/javascript/controllers/option_picker_controller.js").read
  VIEWS = %w[app/views/shop/_option_fields.html.erb app/views/shop/_availability_notice.html.erb
             app/views/shop/show.html.erb app/views/orders/options.html.erb app/views/orders/show.html.erb app/views/orders/index.html.erb].freeze

  test "the picker never builds markup, never evaluates anything, and only writes plain text" do
    assert_no_match(/innerHTML|outerHTML|insertAdjacentHTML|createContextualFragment|document\.write|\beval\(|new Function|\.html\(/, PICKER)
    assert_match(/textContent/, PICKER)
  end

  test "the picker reads numbers from data attributes, never a label's words" do
    assert_no_match(/\.labels\b|\.innerText|label\.textContent|closest\(["']label/, PICKER)
    assert_match(/dataset\.delta/, PICKER)
  end

  test "no view of the choices marks anything html_safe or raw, or has inline script, style or handlers" do
    VIEWS.each do |path|
      source = ROOT.join(path).read
      assert_no_match(/html_safe|\braw[ (]|<script|\sstyle=|\son(click|change|input|submit)=/, source, path)
    end
  end

  test "one availability text for every page" do
    pages = %w[app/views/shop/_availability_notice.html.erb app/views/shop/index.html.erb]
    assert(pages.all? { |path| ROOT.join(path).read.include?("Shop::Options::Disclaimer::TEXT") })
    assert_includes Shop::Options::Disclaimer::TEXT, "may be different from the one you select"
    assert_includes Shop::Options::Disclaimer::TEXT, "customs or import duties"
    assert_no_match(/hackclub|hack club|HackClub/, Shop::Options::Disclaimer::TEXT)
  end
end
