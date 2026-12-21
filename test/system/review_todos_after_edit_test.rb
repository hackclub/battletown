require "application_system_test_case"
require_relative "../support/ships_test_support"

# The admin review page: once the reviewer has typed in the "What should they fix?" list, a check answered No afterwards still adds its to-do, and a
# check flipped back to Yes takes its line away again. What the reviewer typed is kept.
class ReviewTodosAfterEditTest < ApplicationSystemTestCase
  include ShipsTestSupport

  README_TODO = "Update your README to explain what the project is and how to run it".freeze
  NAME_TODO = "Update your first and last name on Hack Club Auth. Don't use a handle, but a preferred name is fine.".freeze

  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @admin = users(:onboarded)
    @teen = users(:new_user)
    @teen.update_columns(display_name: "Casey Teen", created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1), onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    @project = make_project(@teen, name: "Cow Game")
    (7..9).each { |day| code(@teen, Date.new(2026, 11, day), HOUR) }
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

  def answer(key, answer)
    find(".review-check[data-key=#{key}] [data-answer=#{answer}]").click
  end

  def todo_values = all(".todo-list__row textarea", visible: :all).map(&:value).reject(&:empty?)

  # The rows are rebuilt by script after an answer, so wait until they say what is expected (a row's value is not something Capybara can wait on).
  def assert_todos(expected)
    deadline = Time.now + Capybara.default_max_wait_time
    sleep 0.05 until todo_values == expected || Time.now > deadline
    assert_equal expected, todo_values
  end

  test "a check answered No after the reviewer edited the to-do list adds its to-do, keeps their wording, and loses it again on Yes" do
    visit admin_ship_path(@ship)
    # The page answers a few checks by itself once GitHub has (not) been reached; wait for that, so a late answer cannot change the list mid-test.
    assert_no_text "Checking GitHub..."
    assert_no_text "Checking..."
    all(".review-check[data-state=no]").map { |item| item["data-key"] }.each do |key|
      find(".review-check[data-key=#{key}] [data-action='review-checklist#change']").click
      answer(key, "yes")
    end
    answer("name", "no")
    assert_todos [ NAME_TODO ]

    find(".todo-list__row textarea").fill_in(with: "Use your real name on Hack Club Auth")
    assert_todos [ "Use your real name on Hack Club Auth" ]

    answer("readme", "no")
    assert_todos [ "Use your real name on Hack Club Auth", README_TODO ]

    find(".review-check[data-key=readme] [data-action='review-checklist#change']").click
    answer("readme", "yes")
    assert_todos [ "Use your real name on Hack Club Auth" ]
  end

  # Armand, 2026-12-10: "Send: changes needed" did nothing on a ship with two failed checks, one to-do very long. The bar was not wired to the changes form.
  test "Send: changes needed sends the to-dos, including a long one, and moves the ship to changes needed" do
    visit admin_ship_path(@ship)
    assert_no_text "Checking GitHub..."
    assert_no_text "Checking..."
    all(".review-check[data-state=no]").map { |item| item["data-key"] }.each do |key|
      find(".review-check[data-key=#{key}] [data-action='review-checklist#change']").click
      answer(key, "yes")
    end
    answer("name", "no")
    answer("readme", "no")
    long = "CLI's must be released as either a package on a package host (PyPI, crates.io, npm, etc.), or built and attached to a release. #{"x" * 300}"
    assert_todos [ NAME_TODO, README_TODO ]
    find(".todo-list:not([hidden]) [data-todo-list-add]").click
    all(".todo-list__row textarea").last.fill_in(with: long)
    assert_todos [ NAME_TODO, README_TODO, long ]
    accept_confirm { find("[data-review-checklist-target=send]").click }
    assert_no_selector "[data-review-checklist-target=problem]:not([hidden])"
    deadline = Time.now + Capybara.default_max_wait_time
    sleep 0.1 until @ship.reload.status_changes_needed? || Time.now > deadline
    assert @ship.status_changes_needed?, "the ship should be waiting on changes"
    assert_equal [ NAME_TODO, README_TODO, long ], @ship.review_todos
  end

  test "Shift+Return breaks a line inside a to-do and the row grows to hold it, Return still starts the next to-do, and the break is kept when it is sent" do
    visit admin_ship_path(@ship)
    assert_no_text "Checking GitHub..."
    assert_no_text "Checking..."
    all(".review-check[data-state=no]").map { |item| item["data-key"] }.each do |key|
      find(".review-check[data-key=#{key}] [data-action='review-checklist#change']").click
      answer(key, "yes")
    end
    answer("name", "no")
    assert_todos [ NAME_TODO ]
    assert_no_text "Shift+Return adds a line"
    assert_selector "[data-review-checklist-target=noteHint]", visible: :hidden
    assert_equal "What should they fix?", find("#review-bar-note", visible: :all)["aria-label"]

    row = find(".todo-list:not([hidden]) .todo-list__row textarea")
    row.set("")
    row.send_keys "Fix the demo link"
    one_line = row.native.rect.height
    row.send_keys [ :shift, :enter ]
    row.send_keys "then check it on a phone"
    assert_equal "Fix the demo link\nthen check it on a phone", row.value
    assert_operator find(".todo-list:not([hidden]) .todo-list__row textarea").native.rect.height, :>, one_line + 10, "two lines are taller than one"
    assert_equal "Fix the demo link\u2028then check it on a phone", find("#review-bar-note", visible: :all).value

    row.send_keys :enter
    assert_equal 2, all(".todo-list:not([hidden]) .todo-list__row textarea").size, "Return alone adds a row below"
    send_keys "Add a README"

    all(".todo-list:not([hidden]) .todo-list__row").last.hover
    find(".todo-list:not([hidden]) .todo-list__row:last-child .todo-list__remove").click
    assert_equal 1, all(".todo-list:not([hidden]) .todo-list__row textarea").size, "the x takes its own row away"
    find(".todo-list:not([hidden]) [data-todo-list-add]").click
    send_keys "Add a README"

    accept_confirm { find("[data-review-checklist-target=send]").click }
    deadline = Time.now + Capybara.default_max_wait_time
    sleep 0.1 until @ship.reload.status_changes_needed? || Time.now > deadline
    assert_equal [ "Fix the demo link\nthen check it on a phone", "Add a README" ], @ship.review_todos
  end

  # Armand, 2026-12-21: a saved "Changes needed" draft first showed its to-dos as one box of bullet lines, and split into rows only after the page's
  # fetches came back. The list connects after the review controller, so the first render's events reached nobody.
  test "a saved changes-needed draft shows its to-dos as separate rows on first paint, and the rows stay the same nodes" do
    @ship.update_columns(review_draft: { "outcome" => "changes", "note" => "- Fix your playable link\n- Add to your README\n- Commit and push" })
    visit admin_ship_path(@ship)
    rows = "document.querySelectorAll('.review-bar__panel > .todo-list .todo-list__row textarea')"
    using_wait_time(0.5) do # short: the rows must not wait for the activity, README or fraud fetches
      assert_selector ".review-bar__panel > .todo-list .todo-list__row textarea", count: 3, visible: :visible
      assert_selector "#review-bar-note", visible: :hidden
    end
    page.execute_script("window.__todoRows = [...#{rows}]; window.__todoLog = []; new MutationObserver((m) => window.__todoLog.push(m.length)).observe(document.querySelector('.review-bar__panel > .todo-list .todo-list__rows'), { childList: true })")
    assert_no_text "Checking GitHub..."
    assert_no_text "Checking..."
    sleep 1 # the page's own fetches settle
    # A check the page answers No by itself once its fetches return (GitHub not reached) adds its own to-do at the end: that is a new row, not a rebuild.
    assert_equal [ "Fix your playable link", "Add to your README", "Commit and push" ], evaluate_script("[...#{rows}].map((row) => row.value)").first(3)
    assert evaluate_script("window.__todoRows.every((row, index) => row === [...#{rows}][index])"), "the first rows were rebuilt after first paint"
  end
end
