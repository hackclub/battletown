require_relative "admin_sign_in"

# Talking to the admin MCP server (Admin::McpController) in an integration test: a staff token, a JSON-RPC call, and a tool's answer as the Ruby it
# sent. After Save Point's helpers.
module AdminMcpHelpers
  # A staff member's token, as /admin/tokens makes it (shown once): [ token text, record ]. Makes `user` staff (ADMIN_HCA_UIDS).
  def mcp_token_for(user, name: "test")
    ENV["ADMIN_HCA_UIDS"] = [ ENV["ADMIN_HCA_UIDS"], user.hca_uid ].compact_blank.join(",")
    AdminToken.generate!(user: user, name: name)
  end

  def mcp_post(token, method, params = {}, id: 1)
    headers = { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream" }
    headers["Authorization"] = "Bearer #{token}" if token
    post admin_mcp_path, params: { jsonrpc: "2.0", id: id, method: method, params: params }.to_json, headers: headers
  end

  # Calls a tool and returns what it answered: the JSON it sent, or its text when it is an error.
  def mcp_tool(token, name, arguments = {})
    mcp_post(token, "tools/call", { name: name, arguments: arguments })
    assert_response :success
    result = response.parsed_body.fetch("result") { flunk("no result: #{response.body}") }
    @mcp_content = result["content"]
    text = result.dig("content", 0, "text")
    @mcp_error = result["isError"]
    @mcp_error ? text : JSON.parse(unfenced(text))
  end

  # A tool's answer is a note and the JSON between two boundary lines (AdminMcp::Tool::FENCE_NOTE).
  def unfenced(text)
    match = text.match(/\A#{Regexp.escape(AdminMcp::Tool::FENCE_NOTE)}\n=== DATA (\h+) ===\n(.*)\n=== END DATA \1 ===\z/m)
    assert match, "the answer is not fenced: #{text.to_s.first(200)}"
    match[2]
  end

  def mcp_error? = @mcp_error

  def mcp_content = @mcp_content
end
