require "test_helper"

class AdminSnapshotHelperTest < ActionView::TestCase
  include AdminSnapshotHelper
  include IconHelper

  test "with Fraudy's check off a Hackatime project's pill is exactly the plain pill the review page always drew" do
    assert_equal %(<span class="badge chip-name" data-variant="name">pixel-forge · 3h</span>), hackatime_chip("pixel-forge", 10_800)
    assert_equal hackatime_chip("pixel-forge", 10_800), hackatime_chip("pixel-forge", 10_800, fraud: false)
  end

  test "with Fraudy's check on the pill names its project and holds the hidden figures and the checking mark, all from the app's icons" do
    html = Nokogiri::HTML.fragment(hackatime_chip("pixel-forge", 10_800, fraud: true))
    chip = html.at_css("a.badge.chip-name[data-variant=name][data-fraud-project='pixel-forge']")
    assert chip
    assert_nil chip["href"]
    assert_equal %w[human ai total checking], chip.css(".fraud-fig").map { |slot| slot["data-fraud-slot"] }
    assert chip.css(".fraud-fig").all? { |slot| slot.key?("hidden") && slot.at_css("svg[aria-hidden=true]") && slot.at_css("[data-fraud-figure]") }
    assert_equal %w[icon--person icon--robot icon--warning icon--clock], chip.css(".fraud-fig svg").map { |svg| svg["class"].split.last }
    assert_match(/\Apixel-forge · 3h /, chip.text)
  end
end
