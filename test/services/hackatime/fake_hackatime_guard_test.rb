require "test_helper"
require_relative "../../support/hackatime_helper"

# The fake Hackatime points a process-wide setting (the client's base URL) at a local server. A test that started one and never stopped it leaked
# it into every later test in its worker (order-dependent failures). HackatimeHelper#after_teardown now fails such a test and restores the real URL.
class FakeHackatimeGuardTest < ActiveSupport::TestCase
  # A stand-in for a test case: the helper's after_teardown sits above a plain one, as it does in a real test class.
  def probe
    base = Class.new do
      def after_teardown; end
      def name = "probe"
      def flunk(message) = raise(Minitest::Assertion, message)
    end
    Class.new(base) { include HackatimeHelper }.new
  end

  test "a fake left running fails the test that started it, and the real URL is back afterwards" do
    real = Rails.configuration.x.hackatime.base_url
    test_case = probe
    test_case.start_fake_hackatime
    assert_not_equal real, Rails.configuration.x.hackatime.base_url
    error = assert_raises(Minitest::Assertion) { test_case.after_teardown }
    assert_match(/never stopped it/, error.message)
    assert_equal real, Rails.configuration.x.hackatime.base_url
  end

  test "a fake that was stopped passes, and starting two in one test still restores the real URL" do
    real = Rails.configuration.x.hackatime.base_url
    test_case = probe
    test_case.start_fake_hackatime
    test_case.start_fake_hackatime
    test_case.stop_fake_hackatime
    test_case.after_teardown
    assert_equal real, Rails.configuration.x.hackatime.base_url
  end
end
