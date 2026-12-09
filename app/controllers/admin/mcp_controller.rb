# The admin MCP server (AdminMcp): MCP's Streamable HTTP, stateless. Each POST carries one JSON-RPC message and gets one JSON answer. There is no
# session and no event stream, so GET and DELETE answer 405. After Save Point's Admin::McpController.
#
# | Request | Answer |
# |---|---|
# | No token, an unknown or revoked one, or one whose owner is not staff any more | 404, as every admin page answers a stranger |
# | A body over MAX_BODY | 413 |
# | More than REQUESTS_PER_MINUTE with one token | 429 |
# | A good token | The MCP answer, with that staff member's tools |
#
# The session cookie does nothing here: this is not an Admin::BaseController, and a browser cannot add the Authorization header to a cross-site
# request, so the path needs no CSRF check.
class Admin::McpController < ActionController::API
  REQUESTS_PER_MINUTE = 240
  MAX_BODY = 1.megabyte

  before_action :set_no_store
  before_action :authenticate, only: :create
  before_action :limit_rate, only: :create

  def create
    return render_error(413, "Too large.") if request.content_length.to_i > MAX_BODY || request.raw_post.bytesize > MAX_BODY

    answer = AdminMcp.server(@caller).handle_json(request.raw_post)
    # A notification has no answer.
    answer ? render(json: answer) : head(:accepted)
  end

  def unsupported
    head :method_not_allowed, allow: "POST"
  end

  private

  def set_no_store
    response.headers["Cache-Control"] = "no-store"
  end

  def authenticate
    token = AdminToken.authenticate(request.authorization.to_s[/\ABearer +(\S+)\s*\z/i, 1])
    return head(:not_found) unless token&.user&.admin?

    token.used!
    @caller = AdminMcp::Caller.new(user: token.user, token: token)
  end

  # A fixed one-minute window per token, in the cache.
  def limit_rate
    key = "admin_mcp/#{@caller.token.id}/#{Time.current.to_i / 60}"
    count = Rails.cache.increment(key, 1, expires_in: 2.minutes) || (Rails.cache.write(key, 1, expires_in: 2.minutes) && 1)
    return if count.to_i <= REQUESTS_PER_MINUTE

    response.headers["Retry-After"] = "60"
    render_error(429, "Too many requests with this token. Wait a minute.")
  end

  def render_error(status, message)
    render json: { jsonrpc: "2.0", error: { code: -32_000, message: message }, id: nil }, status: status
  end
end
