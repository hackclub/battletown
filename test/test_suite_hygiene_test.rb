require "test_helper"

# Rules for the tests themselves, each one for a kind of flake that has failed CI on an unrelated commit.
class TestSuiteHygieneTest < ActiveSupport::TestCase
  TEST_FILES = Dir[Rails.root.join("test", "**", "*_test.rb")].reject { |path| path.end_with?("/test_suite_hygiene_test.rb") }.freeze

  test "a test that turns Rack::Attack on freezes the clock on a window boundary, or a minute turning over could split its requests" do
    unfrozen = TEST_FILES.select do |path|
      source = File.read(path)
      source.include?("Rack::Attack.enabled = true") && !source.match?(/freeze_throttle_window|travel_to|freeze_time/)
    end

    assert_empty unfrozen.map { |path| Pathname.new(path).relative_path_from(Rails.root).to_s },
                 "these files turn throttling on without freezing time: add `freeze_throttle_window` (test/support/throttle_window.rb)"
  end
end
