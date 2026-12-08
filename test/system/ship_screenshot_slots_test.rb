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

  def slot_input = find("#ship-image-1-file", visible: :all)

  test "choosing a picture shows its preview with the file name, and Remove clears the input" do
    with_feature(:ship_screenshots) do
      visit new_project_ship_path(@project)
      assert_selector ".shot-picker--ready", match: :first
      assert_selector "label.shot-picker__zone", text: /\AAdd( screenshot \d)?\z/, count: 5
      attach_file("ship-image-1-file", @png, make_visible: true)
      within first(".shot-picker") do
        assert_selector "img.shot-picker__preview[src^='data:image']", visible: :visible
        assert_text File.basename(@png)
        assert_no_selector "label.shot-picker__zone", visible: :visible
        click_button "Remove"
        assert_no_selector "img.shot-picker__preview", visible: :visible
        assert_selector "label.shot-picker__zone", visible: :visible
      end
      assert_equal 0, page.evaluate_script("document.getElementById('ship-image-1-file').files.length")
    end
  end

  test "a file that is not a picture is refused in the slot and not kept" do
    with_feature(:ship_screenshots) do
      visit new_project_ship_path(@project)
      attach_file("ship-image-2-file", @text, make_visible: true)
      within all(".shot-picker")[1] do
        assert_text "is not a PNG, JPEG, WebP or GIF picture"
        assert_selector "label.shot-picker__zone", visible: :visible
      end
      assert_equal 0, page.evaluate_script("document.getElementById('ship-image-2-file').files.length")
    end
  end

  test "a required screenshot that is missing is explained right under the first slot, and the summary at the top stays" do
    with_feature(:ship_screenshots) do
      with_feature(:unified_airtable) do
        visit new_project_ship_path(@project)
        fill_in "project_repo_url", with: REPO
        fill_in "project_demo_url", with: "https://play.example.com/farm"
        fill_in "ship_description", with: "Cows with physics"
        choose "No, it is my own idea"
        click_button "Ship it"
        message = "Add at least one screenshot of your project before you submit it."
        assert_selector "#project-errors", text: message
        assert_selector "#ship-image-1-file-error", text: message
        input = slot_input
        assert_equal "true", input["aria-invalid"]
        assert_includes input["aria-describedby"].split, "ship-image-1-file-error"
        # Choosing a picture again clears the slot's message (the top summary belongs to the page that was sent).
        attach_file("ship-image-1-file", @png, make_visible: true)
        assert_no_selector "#ship-image-1-file-error"
      end
    end
  end
end
