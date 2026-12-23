require "test_helper"
require_relative "../support/admin_sign_in"

# /admin/tokens (Admin::TokensController): a staff member's tokens for the admin MCP server.
class AdminTokensTest < ActionDispatch::IntegrationTest
  include AdminSignIn

  setup do
    @staff = users(:onboarded)
    as_admin(@staff)
  end

  test "a stranger and a player get the plain 404" do
    reset!
    get "/admin/tokens"
    assert_response :not_found
    sign_in_as(users(:new_user))
    get "/admin/tokens"
    assert_response :not_found
    post "/admin/tokens", params: { name: "x" }
    assert_response :not_found
    assert_equal 0, AdminToken.count
  end

  test "making a token shows it once with the command, stores only its digest, and is audited" do
    post "/admin/tokens", params: { name: "Claude Code on my laptop" }
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    token = response.body[/btat_[A-Za-z0-9_-]{43}/]
    assert token, "the token is on the page"
    assert_includes response.body, "claude mcp add --transport http battletown http://www.example.com/admin/mcp"

    record = AdminToken.sole
    assert_equal AdminToken.digest(token), record.token_digest
    assert_equal record, AdminToken.authenticate(token)
    assert_not_includes AdminToken.pluck(:token_digest, :name).flatten, token
    event = AdminAuditEvent.find_by!(action: "admin_token_created")
    assert_equal [ "AdminToken", record.id ], [ event.subject_type, event.subject_id ]

    get "/admin/tokens"
    assert_includes response.body, "Claude Code on my laptop"
    assert_not_includes response.body, token, "shown once"
  end

  test "a token needs a name" do
    post "/admin/tokens", params: { name: "  " }
    assert_response :unprocessable_entity
    assert_equal 0, AdminToken.count
  end

  test "revoking one stops it, is audited once, and nobody can revoke another's" do
    token, record = AdminToken.generate!(user: @staff, name: "Old")
    delete "/admin/tokens/#{record.id}"
    assert_redirected_to "/admin/tokens"
    assert record.reload.revoked?
    assert_nil AdminToken.authenticate(token)
    delete "/admin/tokens/#{record.id}"
    assert_equal 1, AdminAuditEvent.where(action: "admin_token_revoked").count

    _, theirs = AdminToken.generate!(user: users(:new_user), name: "Theirs")
    delete "/admin/tokens/#{theirs.id}"
    assert_response :not_found
    assert_not theirs.reload.revoked?
  end
end
