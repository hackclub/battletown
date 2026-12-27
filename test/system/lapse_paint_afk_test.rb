require "application_system_test_case"
require_relative "../support/ships_test_support"

# Automatic AFK detection on the admin review page: the idle stretches it found are painted hatched underneath the reviewer's own paint, a recording
# checked with none says "No AFK spans.", and the reviewer's paint over an idle stretch wins.
class LapsePaintAfkTest < ApplicationSystemTestCase
  include ShipsTestSupport

  LENGTH = 9180
  ACTIVITY = { repo: "public", source: "github", info: {}, readme: 1234, all_authors: false, others_commits: 0, commits: [], spans: [],
               from: Time.utc(2026, 11, 7).to_f, to: Time.utc(2026, 11, 8).to_f, uncommitted: 0 }.freeze

  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @admin = users(:onboarded)
    @teen = users(:new_user)
    @teen.update_columns(display_name: "Casey Teen", created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1), onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    project = make_project(@teen, name: "Freefall")
    code(@teen, Date.new(2026, 11, 7), 10_332)
    @ship = submit_ship(project)
    @ship.update_columns(art_seconds: LENGTH, lapse_seconds: LENGTH, ai_coding_seconds: 0)
    ENV["ADMIN_HCA_UIDS"] = @admin.hca_uid
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @admin.hca_uid, extra: { raw_info: {} })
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
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env
  end

  def with_recording(saved)
    row = { id: "tl1", name: "Freefall", at: Time.utc(2026, 11, 7, 14).to_f, duration: 153.0, tracked: LENGTH, length: LENGTH,
            url: "https://lapse.hackclub.com/timelapse/tl1", playback_url: "https://127.0.0.1:9/none.mp4" }
    ShipLapseSplit.create!({ ship: @ship, timelapse_id: "tl1", length_seconds: LENGTH }.merge(saved))
    stub_method(Ships::RepoActivity, :call, ->(*) { ACTIVITY }) do
      stub_method(Lapse, :timelapses, ->(*, **) { Lapse::Result.new([ row ], true) }) do
        visit admin_ship_path(@ship)
        assert_selector ".lapse-paint video", visible: :all
        yield
      end
    end
  end

  test "idle stretches pre-paint hatched, and the note says how much" do
    with_recording(afk: [ [ 1000, 2800 ] ]) do
      assert_selector ".lapse-paint__seg--afk", count: 1, visible: :all
      assert_text "AFK detection marked 30 min as ineligible"
      style = page.evaluate_script("(() => { const n = document.querySelector('.lapse-paint__seg--afk'); return [n.style.left, n.style.width, getComputedStyle(n).backgroundImage] })()")
      assert_match(/repeating-linear-gradient/, style[2], "the idle stretch is hatched")
      assert_in_delta 1000.0 / LENGTH * 100, style[0].to_f, 0.01
    end
  end

  test "a recording checked with no idle stretch says so" do
    with_recording(afk: []) do
      assert_text "No AFK spans."
      assert_no_selector ".lapse-paint__seg--afk", visible: :all
      assert_no_text "AFK check failed"
    end
  end

  test "the reviewer's paint over an idle stretch is drawn on top of it and counts" do
    with_recording(afk: [ [ 1000, 2800 ] ], segments: [ [ 1000, 2800, "code" ] ]) do
      afk = page.evaluate_script("(() => { const l = [...document.querySelectorAll('.lapse-paint__segs > *')]; return [l.findIndex((n) => n.classList.contains('lapse-paint__seg--afk')), l.findIndex((n) => n.classList.contains('lapse-paint__seg--code'))] })()")
      assert_operator afk[0], :>=, 0
      assert_operator afk[1], :>, afk[0], "the reviewer's paint comes after the hatching, so it covers it"
    end
    parts = ShipLapseSplit.find_by!(ship: @ship, timelapse_id: "tl1").parts
    assert_equal 0, parts[:afk], "no second is left as idle"
    assert_equal 1800, parts[:code]
  end
end
