require "test_helper"

# NpsHelper#nps_orpheus: the one decision that puts Orpheus on a page. Page by page behaviour is in test/integration/nps_orpheus_pages_test.rb.
class NpsHelperTest < ActionView::TestCase
  setup do
    @user = users(:onboarded)
    Flipper.enable(:nps_prompt)
    @verdict = Nps::Cadence.verdict(@user, state: nil)
    stub_page(user: @user, verdict: @verdict)
  end

  # The controller's half, stubbed on the view: who is signed in, what the cadence says, which page and request it is.
  def stub_page(user:, verdict:, controller_path: "dashboard", action: "show", turbo_frame: nil)
    fake_request = Struct.new(:headers, :format) do
      def get? = true
      def xhr? = false
    end.new({ "Turbo-Frame" => turbo_frame }, Mime[:html])
    fake_response = Struct.new(:status).new(200)
    view.define_singleton_method(:signed_in?) { user.present? }
    view.define_singleton_method(:current_user) { user }
    view.define_singleton_method(:nps_verdict) { verdict }
    view.define_singleton_method(:nps_state) { nil }
    view.define_singleton_method(:controller_path) { controller_path }
    view.define_singleton_method(:action_name) { action }
    view.define_singleton_method(:request) { fake_request }
    view.define_singleton_method(:response) { fake_response }
  end

  test "it renders Orpheus when the prompt is due, the flag is on and the page may carry it" do
    html = view.nps_orpheus
    assert_includes html, 'data-controller="nps-orpheus"'
    assert_match(%r{/assets/landing/orpheus-[0-9a-f]+\.webp}, html, "the one picture we have, however it is digested")
  end

  test "it renders once per page, however often it is asked" do
    assert view.nps_orpheus.present?
    assert_nil view.nps_orpheus
  end

  test "it renders nothing when the page opted out with content_for :no_nps_orpheus" do
    view.content_for(:no_nps_orpheus, true)
    assert_nil view.nps_orpheus
  end

  test "it renders nothing on an excluded page, in a turbo frame, or when nothing is due" do
    stub_page(user: @user, verdict: @verdict, controller_path: "orders", action: "show")
    assert_nil view.nps_orpheus
    stub_page(user: @user, verdict: @verdict, turbo_frame: "x")
    assert_nil view.nps_orpheus
    stub_page(user: @user, verdict: nil)
    assert_nil view.nps_orpheus
    stub_page(user: @user, verdict: Nps::Cadence.verdict(@user, state: NpsState.new(last_answered_at: 1.hour.ago)))
    assert_nil view.nps_orpheus
  end

  test "it renders nothing with the flag nps_prompt off" do
    Flipper.disable(:nps_prompt)
    assert_nil view.nps_orpheus
  end

  test "it renders nothing for an error page" do
    view.response.status = 404
    assert_nil view.nps_orpheus
  end
end
