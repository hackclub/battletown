require "application_system_test_case"
require_relative "../support/ships_test_support"

# The review page's ship-level Lapse bar and the approved-hours slider that saves for it: a ship like ship 88 (coded 2.87 h, Hackatime art 2.69 h, all of it
# Lapse). Dragging a Lapse handle fires an input event per pixel; the saves must not race (the last row written is the last position), art must not grow
# past what Hackatime counted, and the right end of the bar must be the whole recorded time.
class LapseSplitSavesTest < ApplicationSystemTestCase
  include ShipsTestSupport

  CONTROLLER = "window.Stimulus.getControllerForElementAndIdentifier(document.querySelector('.hours-slider'), 'hours-slider')".freeze
  RECORDED = 9690 # 2.6917 h: not a multiple of the range's hundredths

  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @admin = users(:onboarded)
    @teen = users(:new_user)
    @teen.update_columns(display_name: "Casey Teen", created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1), onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    project = make_project(@teen, name: "Freefall")
    code(@teen, Date.new(2026, 11, 7), 10_332) # 2.87 hours
    @ship = submit_ship(project)
    @ship.update_columns(art_seconds: RECORDED, lapse_seconds: RECORDED, ai_coding_seconds: 0)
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
    visit admin_ship_path(@ship)
    assert_selector ".hours-slider__notches .hours-slider__tick--end", visible: :all
    assert_selector ".lapse-split__range", count: 2, visible: :all
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env
  end

  # Fires one input event per value, as fast as the page can, on one of the Lapse ranges ("art" or "counted").
  def fire(which, values)
    page.execute_script(<<~JS)
      const range = document.querySelector("#lapse-#{which == :art ? 'art' : 'counted'}-end")
      ;#{values.to_json}.forEach((value) => { range.value = value; range.dispatchEvent(new Event("input", { bubbles: true })) })
    JS
  end

  def settled
    wait_until("the figures were never saved") { !page.evaluate_script("#{CONTROLLER}.saving") }
  end

  def saved_figures = @ship.reload.slice(:reviewer_art_hours, :reviewer_lapse_hours, :reviewer_lapse_coding_hours).transform_values { |value| value&.to_f }

  test "a fast drag of the counted handle saves once the last position, not an older one" do
    page.execute_script("window.saves = []; const f = window.fetch; window.fetch = (u, o) => { if (o && o.method === 'PATCH') window.saves.push(String(o.body)); return f(u, o) }")
    fire(:counted, (0..100).map { |step| (2.69 - step * 0.0069).round(2) }) # 2.69 down to 2.0
    settled
    assert_operator page.evaluate_script("window.saves.length"), :<=, 3, "the many input events were saved one after another"
    figures = saved_figures
    assert_in_delta 2.0, figures[:reviewer_lapse_hours], 0.011
    assert_in_delta 0, figures[:reviewer_lapse_coding_hours].to_f, 0.011
    assert_in_delta 2.0, page.evaluate_script("#{CONTROLLER}.lapseRecordedValue - #{CONTROLLER}.lapseCut"), 0.011
    assert_operator Ships::Limits.for(@ship).lapse_cut / 3600.0, :>=, 0.65
  end

  test "all the Lapse set to coding never counts more art than Hackatime had" do
    fire(:art, (0..60).map { |step| (2.69 - step * 0.0448).round(2).clamp(0, 2.69) }) # art handle down to 0
    fire(:counted, (0..40).map { |step| (step * 0.0673).round(2) }) # and the counted handle to the far end
    settled
    figures = saved_figures
    assert_in_delta 2.69, figures[:reviewer_lapse_coding_hours], 0.011
    assert_nil figures[:reviewer_lapse_hours], "all of the Lapse counts, so the default stands"
    assert_operator figures[:reviewer_art_hours].to_f, :<=, RECORDED / 3600.0 + 0.011
    limits = Ships::Limits.for(@ship)
    assert_operator limits.gross_art, :<=, RECORDED + 40
    assert_in_delta RECORDED / 3600.0, page.evaluate_script("#{CONTROLLER}.grossArt"), 1e-9
  end

  test "dragging back and forth keeps the same base for art" do
    fire(:counted, (0..30).map { |step| (2.69 - step * 0.05).round(2).clamp(0, 2.69) })
    fire(:counted, (0..30).map { |step| (step * 0.0897).round(2) })
    settled
    assert_in_delta RECORDED / 3600.0, page.evaluate_script("#{CONTROLLER}.grossArt"), 1e-9
    assert_nil saved_figures[:reviewer_art_hours]
    assert_nil saved_figures[:reviewer_lapse_hours]
  end

  test "the right end of the counted handle is all of the recorded time" do
    fire(:counted, [ 1.0 ])
    settled
    assert_in_delta 1.0, @ship.reload.reviewer_lapse_hours.to_f, 0.011
    max = page.evaluate_script("parseFloat(document.querySelector('#lapse-counted-end').max)")
    fire(:counted, [ max ])
    settled
    assert_in_delta 0, page.evaluate_script("#{CONTROLLER}.lapseCut"), 1e-9
    assert_selector ".lapse-split__legend[data-lapse-split-target=summary]", text: "", visible: :all
    assert_nil @ship.reload.reviewer_lapse_hours, "all of the recorded time counts"
  end

  # The per-recording paint tells the slider after each of its own saves (lapse-split:change on the window): many in a row must not race either.
  test "a burst of paint totals saves the last one and keeps the art base" do
    page.execute_script(<<~JS)
      ;[...Array(60).keys()].forEach((step) => window.dispatchEvent(new CustomEvent("lapse-split:change", { detail: { cut: step * 0.01, coding: 1.0 } })))
      window.dispatchEvent(new CustomEvent("lapse-split:change", { detail: { cut: 0.5, coding: 2.0 } }))
    JS
    settled
    figures = saved_figures
    assert_in_delta 2.19, figures[:reviewer_lapse_hours], 0.011
    assert_in_delta 2.0, figures[:reviewer_lapse_coding_hours], 0.011
    assert_nil figures[:reviewer_art_hours], "art stays at what Hackatime counted"
    assert_in_delta RECORDED / 3600.0, page.evaluate_script("#{CONTROLLER}.grossArt"), 1e-9
  end
end
