require "application_system_test_case"
require_relative "../support/ships_test_support"
require_relative "../support/ship_images_helper"

# The screenshot slots of the ship form in a real browser (views/ships/_shot_picker, shot_picker_controller.js): choosing a picture shows its preview,
# Remove clears the input, a wrong type is refused in the slot, and a missing required screenshot is explained right under the first slot.
# (Request tests cover what the server does with the files: test/integration/ship_images_test.rb.)
class ShipScreenshotSlotsSystemTest < ApplicationSystemTestCase
  include ShipsTestSupport
  include ShipImagesHelper

  setup do
    OmniAuth.config.test_mode = true
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    (7..9).each { |day| code(@user, Date.new(2026, 11, day), HOUR) }
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @user.hca_uid, extra: { raw_info: {} })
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
    @png = Rails.root.join("tmp", "slot-test-#{SecureRandom.hex(4)}.png")
    File.binwrite(@png, png_bytes(60, 40))
    @text = Rails.root.join("tmp", "slot-test-#{SecureRandom.hex(4)}.txt")
    File.write(@text, "not a picture")
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    FileUtils.rm_f([ @png, @text ])
  end

  def tile(position) = find(".ship-shot[data-position='#{position}']", visible: :all)

  test "choosing a picture shows it in its tile, and the bin clears the input" do
    with_feature(:ship_screenshots) do
      visit new_project_ship_path(@project)
      assert_selector ".ship-shot", count: 1, visible: :visible # only the first empty tile is offered
      attach_file("ship-image-1-file", @png, make_visible: true)
      assert_selector ".ship-shot[data-position='1'][data-state='picked'] img.ship-shot__img[src^='blob:']", visible: :all
      assert_selector ".ship-shot[data-position='2']", visible: :visible # the next empty tile appears
      find(".ship-shot[data-position='1']").hover
      find(".ship-shot[data-position='1'] .ship-shot__bin").click
      assert_selector ".ship-shot[data-position='1'][data-state='empty']", visible: :all
      assert_equal 0, page.evaluate_script("document.getElementById('ship-image-1-file').files.length")
    end
  end

  test "the local preview of a picked picture is allowed by the content security policy and actually loads" do
    with_feature(:ship_screenshots) do
      visit new_project_ship_path(@project)
      attach_file("ship-image-1-file", @png, make_visible: true)
      assert_selector ".ship-shot[data-position='1'][data-state='picked'] img.ship-shot__img[src^='blob:']", visible: :all
      # The src appears the moment the file is picked; the browser decodes the picture a little later. Wait for it (up to 5 seconds) rather than read it at once:
      # a picture the policy blocks never gets a width, so it still fails after the wait.
      loaded = 0
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
      loop do
        loaded = page.evaluate_script("(function(){ var i = document.querySelector(\".ship-shot[data-position='1'] img.ship-shot__img\"); return i.complete ? i.naturalWidth : 0 })()")
        break if loaded.to_i.positive? || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep 0.05
      end
      assert_operator loaded.to_i, :>, 0, "a blob: picture blocked by img-src would stay at naturalWidth 0"
    end
  end

  test "a file that is not a picture is refused and not kept" do
    with_feature(:ship_screenshots) do
      visit new_project_ship_path(@project)
      attach_file("ship-image-1-file", @text, make_visible: true)
      assert_selector ".ship-shots__problem, [data-ship-form-target='shotProblem']", text: "is not a PNG, JPEG, WebP or GIF picture", visible: :all
      assert_equal 0, page.evaluate_script("document.getElementById('ship-image-1-file').files.length")
    end
  end

  test "Submit stays off until a screenshot is added and ticked, and What's left says which" do
    with_feature(:ship_screenshots) do
      visit new_project_ship_path(@project)
      fill_in "ship_description", with: "Cows with physics"
      assert_selector ".ship-side button[name=ship_action][value=submit][disabled]"
      assert_selector ".ship-left li[data-todo='shots'][data-met='0']", text: "Add a screenshot"
      attach_file("ship-image-1-file", @png, make_visible: true)
      assert_selector ".ship-left li[data-todo='shots'][data-met='0']", text: "Tick what the screenshot shows"
      check "confirm-shots"
      assert_selector ".ship-left li[data-todo='shots'][data-met='1']", visible: :all
    end
  end
end
