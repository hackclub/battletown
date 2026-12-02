require "test_helper"

class Nps::WindowTokenTest < ActiveSupport::TestCase
  DATE = Date.new(2026, 11, 12)

  setup { @user = users(:onboarded) }

  test "a window round-trips for the person it was made for" do
    assert_equal DATE, Nps::WindowToken.parse(@user, Nps::WindowToken.generate(@user, DATE))
  end

  test "another person, a tampered value, an expired one and anything else is nil" do
    token = Nps::WindowToken.generate(@user, DATE)
    assert_nil Nps::WindowToken.parse(users(:new_user), token)
    assert_nil Nps::WindowToken.parse(@user, token[0..-2] + (token[-1] == "a" ? "b" : "a"))
    assert_nil Nps::WindowToken.parse(@user, Nps::WindowToken.generate(@user, DATE, now: Time.current - 61.minutes))
    assert_equal DATE, Nps::WindowToken.parse(@user, Nps::WindowToken.generate(@user, DATE, now: Time.current - 59.minutes))
    [ nil, "", "short", "a" * 500, 123, [ token ] ].each { |value| assert_nil Nps::WindowToken.parse(@user, value), value.inspect }
  end

  test "it is not the Slack link's token and the Slack token is not it" do
    assert_nil Nps::Token.parse(Nps::WindowToken.generate(@user, DATE))
    assert_nil Nps::WindowToken.parse(@user, Nps::Token.generate(@user, DATE))
  end
end
