require "test_helper"

# /dev/styleguide: every token and shared component on one page. Development only; a 404 everywhere else, signed in or
# not (same answer as an unknown path), like the other dev pages.
class StyleguideTest < ActionDispatch::IntegrationTest
  def in_env(name)
    original = Rails.env
    Rails.env = name
    yield
  ensure
    Rails.env = original
  end

  setup do
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
  end

  teardown { Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed }

  test "404 in test and production, with no hint the page exists" do
    get "/dev/styleguide"
    assert_response :not_found

    %w[test production].each do |env|
      in_env(env) do
        get "/dev/styleguide"
        assert_response :not_found, env
      end
    end
  end

  test "development shows it without logging in, with every component and a passing contrast table" do
    in_env("development") { get "/dev/styleguide" }
    assert_response :success
    assert_select "h1", "Battletown style guide"
    assert_select ".dev-only", minimum: 1
    assert_select ".site-header, #nav", 0, "the header preview is gone with the header"
    %w[.btn[data-variant=primary] .slab-btn .btn[data-size=lg] .btn[data-variant=destructive] .btn[data-variant=ghost] .field__error .toggle__input .card[data-variant=chunky] .card[data-variant=panel] .band--map .badge[data-variant=success]
       .meter--boss .meter--goal .meter--prize progress.meter__bar .table .alert[data-variant=destructive] .toast[data-category=notice] .empty
       .list].each do |selector|
      assert_select selector, minimum: 1, message: "missing #{selector}"
    end
    assert_select "ul.sg-swatches li.sg-swatch", DesignSystem::Tokens.colors.size
    assert_select "#colours td .badge[data-variant=destructive]", 0, "a contrast pair fails"
    assert_select "#colours td .badge[data-variant=success]", DesignSystem::Contrast::PAIRS.size
  end

  test "the page uses no inline style or script, so the CSP keeps working" do
    in_env("development") { get "/dev/styleguide" }
    assert_select "[style]", 0
    assert_select "script:not([src]):not([nonce])", 0
    assert_no_match(/\son[a-z]+=/, response.body)
  end
end
