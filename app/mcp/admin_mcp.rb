# The admin MCP server: the admin pages' reads and a few of their writes, and the analytics, as tools for Claude, at POST /admin/mcp
# (Admin::McpController). Stateless: each request builds a server for the staff member whose token it carries (AdminToken, made on /admin/tokens), so
# a tool acts with that person's power and nothing more. After Save Point's admin MCP server.
#
# | Kind | Tools | Where |
# |---|---|---|
# | Read | admin_summary, metrics, find_people, get_person, find_projects, get_project, find_ships, get_ship, get_ship_screenshot, list_orders, list_quests | Tools::Overview, People, Projects, Ships, Orders |
# | Analytics | describe_schema, query_sql, funnel, audit_log | Tools::Analytics, Tools::Audit |
# | Write | prereview_ship, set_reviewer_ai, set_reviewer_figures, mark_order_shipped | The services the pages call: Ships::ReviewDraft, Ships::AiCoding, Orders::Ship |
#
# No tool approves, rejects or sends a ship back: a reviewer presses Send on the review page. A pre-review (prereview_ship) only fills the page's
# draft with suggested answers. Before any tool runs, AdminMcp::Tool writes an mcp_tool_called row to the staff audit trail; if it fails, the tool
# does not run.
module AdminMcp
  INSTRUCTIONS = <<~TEXT.squish.freeze
    Battletown admin tools. Most players are teenagers: share only what the task needs, and ask get_person for contact details only when the task needs them.
    Start with a typed finder (find_ships, find_people, find_projects), or describe_schema before query_sql.
    Every call is written to the staff audit trail, with the tool and the record ids it names.
    To pre-review a ship: get_ship (and get_ship_screenshot for each picture), then prereview_ship with an answer and a one-line reason for each check.
    No tool decides a ship: a reviewer checks the suggestions on the review page and presses Send.
    Write tools (prereview_ship, set_reviewer_ai, set_reviewer_figures, mark_order_shipped) change real data, and mark_order_shipped messages the buyer:
    confirm each with the human first.
  TEXT

  # The staff member a request is for, and the token it came with.
  Caller = Data.define(:user, :token)

  # A tool's own refusal, with a message for Claude to read. Anything else a tool raises is a failure.
  class Refused < StandardError; end

  # Every tool, for the server to offer.
  def self.tools
    [ Tools::Overview::AdminSummary, Tools::Overview::Metrics,
      Tools::People::FindPeople, Tools::People::GetPerson,
      Tools::Projects::FindProjects, Tools::Projects::GetProject,
      Tools::Ships::FindShips, Tools::Ships::GetShip, Tools::Ships::GetShipScreenshot,
      Tools::Ships::PrereviewShip, Tools::Ships::SetReviewerAi, Tools::Ships::SetReviewerFigures,
      Tools::Orders::ListOrders, Tools::Orders::ListQuests, Tools::Orders::MarkOrderShipped,
      Tools::Analytics::DescribeSchema, Tools::Analytics::QuerySql, Tools::Analytics::Funnel,
      Tools::Audit::AuditLog ]
  end

  def self.server(caller)
    MCP::Server.new(name: "battletown", version: "1.0.0", instructions: INSTRUCTIONS, tools: tools, server_context: { caller: caller })
  end
end
