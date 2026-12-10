require "application_system_test_case"
require_relative "../support/ships_test_support"

# The admin review page's approved-hours slider on a ship shorter than a few steps (0.27 hours, with 0.25 hour steps): it used to have one position, so the
# blue handle could not move, and every label sat on the far left of the bar. The slider now uses a finer step for such a ship.
class HoursSliderSmallShipTest < ApplicationSystemTestCase
  include ShipsTestSupport

  CONTROLLER = "window.Stimulus.getControllerForElementAndIdentifier(document.querySelector('.hours-slider'), 'hours-slider')".freeze

  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @admin = users(:onboarded)
    @teen = users(:new_user)
    @teen.update_columns(display_name: "Casey Teen", created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1), onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    @project = make_project(@teen, name: "Freefall")
    code(@teen, Date.new(2026, 11, 7), 972) # 0.27 hours
    @ship = submit_ship(@project)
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

  def approved_field = page.evaluate_script("document.getElementById('ship-approved-hours').value")

  test "a 0.27 hour ship's slider has room: its labels spread out and the blue handle moves" do
    visit admin_ship_path(@ship)
    assert_selector ".hours-slider__notches .hours-slider__tick--end", visible: :all
    assert_in_delta 0.01, page.evaluate_script("#{CONTROLLER}.stepValue"), 1e-9

    # The three notches sit in order along the bar, not all at its left end.
    ats = page.evaluate_script("[...document.querySelectorAll('.hours-slider__tick--notch')].map((el) => parseFloat(el.style.getPropertyValue('--at')))")
    assert_equal 3, ats.uniq.size
    assert_equal ats.sort, ats

    # The blue handle goes to every position and the hidden field follows: it can be lowered from all the hours allowed.
    assert_equal "", approved_field
    page.execute_script("const range = document.querySelector('.hours-slider__range'); range.value = 10; range.dispatchEvent(new Event('input', { bubbles: true }))")
    assert_equal "0.1", approved_field
  end

  # The approval panel shows once every check is answered Yes.
  def pass_every_check
    assert_no_text "Checking GitHub..."
    assert_no_text "Checking..."
    all(".review-check[data-state=no]").map { |item| item["data-key"] }.each do |key|
      find(".review-check[data-key=#{key}] [data-action='review-checklist#change']").click
      find(".review-check[data-key=#{key}] [data-answer=yes]").click
    end
    assert_selector ".hours-slider__tick--end"
  end

  test "no label sticks out of the bar's box at either end" do
    visit admin_ship_path(@ship)
    pass_every_check
    outside = page.evaluate_script(<<~JS)
      (() => {
        const box = document.querySelector(".hours-slider__notches").getBoundingClientRect()
        return [...document.querySelectorAll(".hours-slider__notches b")].filter((b) => { const r = b.getBoundingClientRect(); return r.width > 0 && (r.left < box.left - 0.5 || r.right > box.right + 0.5) }).length
      })()
    JS
    assert_equal 0, outside
  end

  test "pressing the middle of the bar moves the blue handle there" do
    visit admin_ship_path(@ship)
    pass_every_check
    find(".hours-slider__seg--fill").click # the bar is drawn over the range input; its middle
    wait_until("the approved hours field never took the bar's middle") { approved_field.present? }
    assert_in_delta 0.135, approved_field.to_f, 0.03
  end

  test "the art handle goes to a figure and back to 0 hours" do
    visit admin_ship_path(@ship)
    # The panel is hidden until every check is answered, and a hidden bar has no width: a drag measured against it would land somewhere else.
    pass_every_check
    assert_operator page.evaluate_script("#{CONTROLLER}.notchesTarget.getBoundingClientRect().width"), :>, 100
    page.execute_script("#{CONTROLLER}.setFigures(0, 0.2)")
    assert_in_delta 0.2, page.evaluate_script("#{CONTROLLER}.artHours"), 1e-9
    # A drag that ends at the bar's far left end is zero hours.
    page.execute_script(<<~JS)
      const c = #{CONTROLLER}
      c.dragging = "art"
      c.dragMove({ clientX: c.notchesTarget.getBoundingClientRect().left - 5 })
      c.dragging = null
    JS
    assert_in_delta 0, page.evaluate_script("#{CONTROLLER}.artHours"), 1e-9
  end
end
