require "test_helper"

class StaffUiTest < ActionDispatch::IntegrationTest
  def in_env(name)
    original = Rails.env
    Rails.env = name
    yield
  ensure
    Rails.env = original
  end

  test "landing page shows exactly one Dev login in development, in the footer, as a green dev-only chip with a CSRF form" do
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    in_env("development") { get "/" }
    assert_response :success

    assert_select "button", text: "Dev login", count: 1
    assert_select "form[action='/dev_login']", 1
    assert_select "footer .dev-only form[action='/dev_login'][method='post'][data-turbo='false']", 1 do
      assert_select "input[name='authenticity_token'][type='hidden']", 1 do |tokens|
        assert tokens.first["value"].present?
      end
      assert_select "button", "Dev login"
    end
    assert_select ".hero form[action='/dev_login']", 0
    assert_select ".admin-only", 0
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  test "Dev login is absent outside development" do
    get "/"
    assert_response :success
    assert_select "form[action='/dev_login']", 0
    assert_select ".dev-only", 0
    assert_select "button", text: "Dev login", count: 0
  end

  test "Dev login is in the footer of every page, so other pages show it once too" do
    in_env("development") do
      get "/auth/failure" # sessions#failure redirects, with a notice, to the page that renders the footer
      follow_redirect!
      assert_response :success
      assert_select "button", text: "Dev login", count: 1
    end
  end

  test "no admin-only UI for signed-out visitors" do
    get "/"
    assert_select ".admin-only", 0
  end

  test "admin tables scroll inside their own box on phones, with a positioned box so hidden headings cannot escape it" do
    theme = Rails.root.join("app/assets/tailwind/theme/table.css").read
    assert_match(/:is\(\.admin-page, \.dev-page\) \.table-container \{ position: relative; \}/, theme)
    assert_match(/\.table-container \{[^}]*overflow-x: auto/m, theme)
  end

  test "the staff chip button is the button variant staff-chip, and the staff stylesheet no longer restyles a .btn" do
    css = Rails.root.join("app/assets/stylesheets/staff.css").read
    theme = Rails.root.join("app/assets/tailwind/theme/button.css").read
    assert_no_match(/\.btn/, css.gsub(%r{/\*.*?\*/}m, ""), "staff.css must not restyle the shared button")
    assert_match(/\.btn\[data-variant="staff-chip"\] \{[^}]*--btn-bg: transparent/, theme)
    assert_match(/\.btn\[data-variant="staff-chip"\]:hover[^{]*\{[^}]*--btn-border: var\(--staff-border\)/, theme)
    assert_match(/\.dev-only :is\(\.input[^{]*\{ max-width: 100%/, css, "staff form fields must not overflow a phone")
  end
end
