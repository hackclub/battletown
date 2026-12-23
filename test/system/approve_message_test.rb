require "application_system_test_case"
require_relative "../support/ships_test_support"
require_relative "../support/quests_helper"

# The admin review page: on Approve the bar's one message box takes an optional message to the player. It is kept apart from the Changes needed / Reject note,
# saved with the draft, restored on reload, and sent with the approval.
class ApproveMessageTest < ApplicationSystemTestCase
  include ShipsTestSupport
  include QuestsHelper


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

  # Every check Yes, so the bar offers Approve.
  def pass_everything
    assert_no_text "Checking GitHub..."
    assert_no_text "Checking..."
    all(".review-check[data-state=no]").map { |item| item["data-key"] }.each do |key|
      find(".review-check[data-key=#{key}] [data-action='review-checklist#change']").click
      answer(key, "yes")
    end
    all(".review-check[data-state=open]").map { |item| item["data-key"] }.each { |key| answer(key, "yes") }
  end

  # Send saves the draft first and only then presses the real form, whose confirm opens a moment later: wait for it, then accept.
  def send_and_confirm
    find("[data-review-checklist-target=send]").click
    deadline = Time.now + Capybara.default_max_wait_time
    begin
      page.driver.browser.switch_to.alert.accept
    rescue Selenium::WebDriver::Error::NoSuchAlertError
      raise if Time.now > deadline
      sleep 0.1
      retry
    end
  end

  def box = find("#review-bar-note", visible: :all)

  def wait_for_draft(key, value)
    deadline = Time.now + Capybara.default_max_wait_time
    sleep 0.1 until @ship.reload.review_draft[key] == value || Time.now > deadline
    assert_equal value, @ship.review_draft[key]
  end

  test "Approve offers an optional message box with a name and a placeholder and no hint line, autosaves it, restores it, and sends it with the approval" do
    visit admin_ship_path(@ship)
    pass_everything
    assert_selector "[data-review-checklist-target=send]", text: "Confirm approval"
    assert_selector "label[for=review-bar-note]", text: "Message to the player (optional)"
    assert_nil box["aria-label"]
    assert_equal "Say something nice", box["placeholder"]
    assert box.visible?
    assert_selector "[data-review-checklist-target=noteHint]", visible: :hidden
    assert_equal "", box.value

    box.fill_in(with: "i love this so much, good work!")
    wait_for_draft("approval_message", "i love this so much, good work!")
    assert_equal "", @ship.review_draft["note"].to_s, "the approval message never lands in the note"

    visit admin_ship_path(@ship)
    assert_equal "i love this so much, good work!", box.value, "restored on reload"
    assert_no_text "Checking GitHub..."
    assert_no_text "Checking..."
    assert_selector "[data-review-checklist-target=send]:not([disabled])", text: "Confirm approval"

    send_and_confirm
    deadline = Time.now + Capybara.default_max_wait_time
    sleep 0.1 until @ship.reload.status_approved? || Time.now > deadline
    assert @ship.status_approved?
    assert_equal "i love this so much, good work!", @ship.approval_message
  end

  test "Approve also offers changes for next time as a to-do list: autosaved, restored, sent with the approval, and gone on the other outcomes" do
    visit admin_ship_path(@ship)
    pass_everything
    assert_selector "label[for^=ship-next-time-todos]", text: "Changes for next time (optional)"
    row = find("[data-review-checklist-target=nextTime] .todo-list__row textarea")
    row.fill_in(with: "Move your playable link to a GitHub release")
    row.send_keys(:enter)
    all("[data-review-checklist-target=nextTime] .todo-list__row textarea").last.fill_in(with: "Add a README")
    wait_for_draft("next_time_todos", "Move your playable link to a GitHub release\nAdd a README")
    assert_equal "", @ship.review_draft["approval_message"].to_s, "the to-dos never land in the message"

    visit admin_ship_path(@ship)
    assert_equal [ "Move your playable link to a GitHub release", "Add a README" ], all("[data-review-checklist-target=nextTime] .todo-list__row textarea").map(&:value), "restored on reload"

    find("[data-review-checklist-target=menu] summary").click if page.has_css?("[data-review-checklist-target=menu] summary", wait: 0)
    find("[data-review-checklist-target=outcome][data-outcome=changes]").click
    assert_no_selector "[data-review-checklist-target=nextTime]"
    find("[data-review-checklist-target=menu] summary").click if page.has_css?("[data-review-checklist-target=menu] summary", wait: 0)
    find("[data-review-checklist-target=outcome][data-outcome=approve]").click
    assert_selector "[data-review-checklist-target=nextTime]"
    assert_no_text "Checking GitHub..."
    assert_no_text "Checking..."
    assert_selector "[data-review-checklist-target=send]:not([disabled])", text: "Confirm approval"

    send_and_confirm
    deadline = Time.now + Capybara.default_max_wait_time
    sleep 0.1 until @ship.reload.status_approved? || Time.now > deadline
    assert @ship.status_approved?
    assert_equal [ "Move your playable link to a GitHub release", "Add a README" ], @ship.next_time_todos
  end

  test "switching outcomes keeps the approve message and the note apart" do
    visit admin_ship_path(@ship)
    pass_everything
    box.fill_in(with: "Great job")
    find("[data-review-checklist-target=menu] summary").click if page.has_css?("[data-review-checklist-target=menu] summary", wait: 0)
    find("[data-review-checklist-target=outcome][data-outcome=changes]").click
    assert_no_selector "label[for=review-bar-note]"
    assert_no_selector "#review-bar-note[placeholder='Say something nice']", visible: :all
    refute_includes todo_texts, "Great job"
    find(".todo-list:not([hidden]) .todo-list__row textarea").fill_in(with: "Fix the demo link")
    find("[data-review-checklist-target=menu] summary").click if page.has_css?("[data-review-checklist-target=menu] summary", wait: 0)
    find("[data-review-checklist-target=outcome][data-outcome=approve]").click
    assert_equal "Great job", box.value, "the approve message came back, not the to-do"
    wait_for_draft("approval_message", "Great job")
    assert_equal "Fix the demo link", @ship.review_draft["note"]
  end

  # --- a quest answered No puts its line in the approval message ---

  def attach_quests(*titles)
    Flipper.enable(:quests)
    titles.each_with_index.map do |title, index|
      quest = make_quest(starts_on: Date.new(2026, 11, 9), title: title, difficulty: %w[medium easy hard][index])
      ShipQuest.create!(ship: @ship, quest: quest, user: @teen, note: "Did it.")
      quest
    end
  end

  def answer_no(quest)
    item = find(".review-check[data-key=quest_#{quest.id}]")
    item.find("[data-action='review-checklist#change']").click if item["data-state"] == "yes"
    answer("quest_#{quest.id}", "no")
  end

  def answer_yes(quest)
    find(".review-check[data-key=quest_#{quest.id}] [data-action='review-checklist#change']").click
    answer("quest_#{quest.id}", "yes")
  end

  def cursor_at_end?
    page.evaluate_script("(() => { const b = document.getElementById('review-bar-note'); return document.activeElement === b && b.selectionStart === b.value.length && b.selectionEnd === b.value.length })()")
  end

  test "a quest answered No fills the message with its line and the cursor after because, and Yes takes it out again" do
    duck, = attach_quests("Gameception")
    visit admin_ship_path(@ship)
    pass_everything
    assert_equal "", box.value
    answer_no(duck)
    assert_selector "[data-review-checklist-target=send]", text: "Confirm approval"
    assert_equal "The \"Gameception\" quest wasn't counted because ", box.value
    assert cursor_at_end?, "the cursor waits right after because"
    answer_yes(duck)
    assert_equal "", box.value
    assert_equal "Say something nice", box["placeholder"]
  end

  test "the pre-review's reason is written into the line, one line per quest that is not counted" do
    duck, goat = attach_quests("Gameception", "Goat farm")
    @ship.update_columns(review_draft: { "suggested" => { "quest_#{duck.id}" => "no" }, "reasons" => { "quest_#{duck.id}" => "the level it names is not in the build." }, "suggested_by" => "claude" })
    visit admin_ship_path(@ship)
    pass_everything
    answer_no(duck) if all(".review-check[data-key=quest_#{duck.id}][data-state=no]").empty?
    assert_equal "The \"Gameception\" quest wasn't counted because the level it names is not in the build.", box.value
    answer_no(goat)
    assert_equal "The \"Gameception\" quest wasn't counted because the level it names is not in the build.\nThe \"Goat farm\" quest wasn't counted because ", box.value
    answer_yes(duck)
    assert_equal "The \"Goat farm\" quest wasn't counted because ", box.value
  end

  test "a message the reviewer has typed in is never overwritten, and a reload does not repeat the lines" do
    duck, goat = attach_quests("Gameception", "Goat farm")
    visit admin_ship_path(@ship)
    pass_everything
    answer_no(duck)
    box.send_keys("the screenshot is missing.")
    wait_for_draft("approval_message", "The \"Gameception\" quest wasn't counted because the screenshot is missing.")
    answer_no(goat)
    answer_yes(duck)
    assert_equal "The \"Gameception\" quest wasn't counted because the screenshot is missing.", box.value
    answer_yes(goat)

    visit admin_ship_path(@ship)
    assert_equal "The \"Gameception\" quest wasn't counted because the screenshot is missing.", box.value, "restored once, not doubled"
  end

  test "the lines are kept once on a reload when nobody has typed in the box" do
    duck, = attach_quests("Gameception")
    visit admin_ship_path(@ship)
    pass_everything
    answer_no(duck)
    wait_for_draft("approval_message", "The \"Gameception\" quest wasn't counted because ")
    visit admin_ship_path(@ship)
    assert_equal 1, box.value.scan("quest wasn't counted").size
    answer_yes(duck)
    assert_equal "", box.value
  end

  test "Send on Approve refuses a line that still ends at because, and says which quest" do
    duck, = attach_quests("Gameception")
    visit admin_ship_path(@ship)
    pass_everything
    answer_no(duck)
    find("[data-review-checklist-target=send]").click
    assert_selector "[data-review-checklist-target=problem]", text: "Say why the \"Gameception\" quest wasn't counted."
    assert cursor_at_end?
    assert @ship.reload.status_submitted?, "nothing was sent"
    box.send_keys("it does not run.")
    assert_selector "[data-review-checklist-target=problem]", visible: :hidden
    send_and_confirm
    deadline = Time.now + Capybara.default_max_wait_time
    sleep 0.1 until @ship.reload.status_approved? || Time.now > deadline
    assert_equal "The \"Gameception\" quest wasn't counted because it does not run.", @ship.approval_message
  end

  def todo_texts = all(".todo-list__row textarea", visible: :all).map(&:value)
end
