module AdminMcp::Tools::Audit
  # The staff audit trail (/admin/audit, AdminAuditEvent): every staff write, and every admin MCP tool call (mcp_tool_called).
  class AuditLog < AdminMcp::Tool
    reads "audit_log", "Read the staff audit trail",
          "The staff audit trail, newest first: who did what to which record, with the ids and short facts the action keeps (never a player's text, an " \
          "email or a query's text). Every admin MCP call is in it as mcp_tool_called, with the tool and the record ids it named. Answers { total, events }.",
          { action: { type: "string", enum: AdminAudit::ACTIONS, description: "Only this action, such as ship_approved or mcp_tool_called." },
            actor_id: { type: "integer", description: "Only what this staff member did." },
            subject_type: { type: "string", maxLength: 40, description: "Only about this kind of record, such as Ship or User." },
            subject_id: { type: "integer", description: "With subject_type: only about this record." },
            since: { type: "string", description: "At or after, ISO 8601, such as 2026-12-08 or 2026-12-08T17:00:00Z." },
            **AdminMcp::Tool::PAGE }

    def self.run(args, _caller)
      events = AdminAuditEvent.includes(:actor).newest_first
      events = events.where(action: args[:action]) if args[:action].presence_in(AdminAudit::ACTIONS)
      events = events.where(actor_id: args[:actor_id]) if args[:actor_id]
      events = events.where(subject_type: text(args[:subject_type], max: 40)) if args[:subject_type].present?
      events = events.where(subject_id: args[:subject_id]) if args[:subject_id]
      events = events.where(created_at: since(args[:since])..) if args[:since].present?
      total, rows = page(events, args)
      { total: total, events: rows.map { AdminMcp::Present.audit_event(it) } }
    end

    def self.since(text) = (Time.zone.parse(text.to_s) rescue nil) || raise(AdminMcp::Refused, "since is not a date: #{text.to_s.first(40)}.")
  end
end
