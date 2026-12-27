require "test_helper"
require_relative "../support/hackatime_helper"
require_relative "../support/profiles_helper"

# The last onboarding step (Enter Battletown) says nothing about the profile (Armand, 2026-12-08: the note was cut); Settings explains it. There is no checkbox: nothing to opt in to and nothing to opt out of.
class OnboardingProfileNoteTest < ActionDispatch::IntegrationTest
  include HackatimeHelper
  include ProfilesHelper

  teardown { reset_omniauth }

  def at_last_step(user)
    user.update!(onboarding_step: 6, prize_key: "tshirt")
    connect_hackatime(user)
    sign_in_as user
  end

  test "the last step has no profile note and no checkbox" do
    user = users(:new_user)
    at_last_step(user)
    get onboarding_step_path("celebrate")
    assert_response :success
    assert_select "#profile-check", 0
    assert_select "input[type=checkbox]", 0
    assert_not_includes response.body, "Every player has a profile page"
    assert_not_includes response.body, "Newbie", "the real name from Hack Club Auth is never shown"
  end

  test "finishing needs nothing about a profile, and the player already has an address and no display name" do
    user = users(:new_user)
    at_last_step(user)
    patch onboarding_step_path("celebrate")
    assert_redirected_to dashboard_path
    user.reload
    assert_match(/\A[a-z0-9]{10,12}\z/, user.public_slug)
    assert_nil user.profile_name
  end

  test "a visibility field sent anyway changes nothing, and neither does an address or a name" do
    user = users(:new_user)
    slug = user.public_slug
    at_last_step(user)
    patch onboarding_step_path("celebrate"), params: { user: { profile_visible: "0", public_slug: "hijacked123", profile_name: "x@y.z" } }
    assert_response :redirect
    user.reload
    assert_equal slug, user.public_slug
    assert_nil user.profile_name
  end
end
