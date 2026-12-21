require "application_system_test_case"
require_relative "../support/ships_test_support"

# The admin review page on a ship with a possible double claim (UnifiedYsws::DoubleClaim): it opens on Reject with the reason in the box, sends nothing,
# and keeps a reviewer's own saved outcome.
class ReviewDoubleClaimDefaultTest < ApplicationSystemTestCase
  include ShipsTestSupport

  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @admin = users(:onboarded)
    @teen = users(:new_user)
    @teen.update_columns(display_name: "Casey Teen", created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1), onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    @project = make_project(@teen, name: "Cow Game")
    (7..9).each { |day| code(@teen, Date.new(2026, 11, day), HOUR) }
    @ship = submit_ship(@project)
    @config = Airtable::UnifiedLookupConfig.current
    @was_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    record = { "id" => "recSCRAPSV20000000", "createdTime" => "2026-12-14T10:00:00.000Z",
               "fields" => { @config.field(:code_url) => @ship.repo_url, @config.field(:program) => [ "recSCRAPSV20000000" ], @config.field(:program_name) => "Scraps v2",
                             @config.field(:approved_at) => "2026-12-14", @config.field(:hours) => 5.3, @config.field(:email) => @teen.email } }
    UnifiedYsws::DoubleClaim.searcher = ->(_ship, _email) { [ record ] }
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
    Rails.cache = @was_cache
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env
  end

  REASON = "Rejected:\n- Scraps v2 approved 5.3 hours on 12/14/2026 for the same code URL, after this ship's window began (11/7/2026), so the same time may already be paid for.".freeze

  test "a ship with a possible double claim opens on Reject with the reason in the box, with no draft at all" do
    visit admin_ship_path(@ship)
    assert_selector ".review-split[data-sends=reject]"
    assert_selector ".review-bar__panel", visible: :visible
    assert_equal REASON, find("#review-bar-note").value
    assert @ship.status_submitted?
  end

  test "a pre-review's to-dos do not override the Reject default, but a saved Changes needed pick is kept" do
    @ship.update_columns(review_draft: { "note" => "- Fix the link", "suggested_fields" => { "note" => "- Fix the link" } })
    visit admin_ship_path(@ship)
    assert_selector ".review-split[data-sends=reject]"
    assert_equal REASON, find("#review-bar-note").value

    @ship.update_columns(review_draft: { "outcome" => "changes", "note" => "- Fix the link" })
    visit admin_ship_path(@ship)
    assert_selector ".review-split[data-sends=changes]"
    assert_equal "Fix the link", all(".todo-list__row textarea", visible: :visible).first.value
  end
end
