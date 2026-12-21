# The shapes the tools send, built from what the admin pages show and no more (after Save Point's AdminMcp::Present). A list names a person by their
# display name and id only, as the staff lists do; an email or Slack id is only on one person's own page (get_person), which writes `user_viewed` to the
# audit trail as the page does. Each shape names its records by ID, so a tool's answer stays small and a follow-up call can open any of them.
module AdminMcp::Present
  module_function

  def hours(seconds) = (seconds.to_i / 3600.0).round(2)

  # Who a row is about, as every staff list names them.
  def user_ref(user) = user && { id: user.id, display_name: user.display_name.presence }

  # A staff member, by first word of their display name (as the review queue names a reviewer).
  def staff(user) = user&.display_name.presence

  # A row of the ships list (the review queue).
  def ship(ship)
    { id: ship.id, project_id: ship.project_id, project: ship.project&.name, user: user_ref(ship.user), status: ship.status,
      submitted_at: ship.submitted_at, coded_hours: hours(ship.coded_seconds), window: { from: ship.window_start_date, to: ship.window_end_date },
      approved_hours: (hours(ship.approved_seconds) if ship.approved_seconds), reviewer: staff(ship.reviewer), reviewed_at: ship.reviewed_at,
      reviewing_now: (staff(ship.claimed_by) if ship.claimed_by_id && Ships::Claim.live?(ship)), tutorial_based: ship.tutorial_based }
  end

  # A row of the projects list. `coded_seconds` is the project's counted time (Projects::CodedTime).
  def project(project, coded_seconds: nil)
    { id: project.id, name: project.name, kind: project.kind, user: user_ref(project.user), status: project.status, active: project.active,
      review_status: project.review_status, reviewed_at: project.reviewed_at, created_at: project.created_at,
      coded_hours: (hours(coded_seconds) unless coded_seconds.nil?), repo_url: project.repo_url.presence, demo_url: project.demo_url.presence }
  end

  # A row of the orders list. No address, tracking number or note: the order's admin page opens those (the address through its audited reveal).
  def order(order)
    { id: order.id, user: user_ref(order.user), kind: order.kind, item: order.prize_name, item_key: order.prize_key, coins: order.coins, status: order.status,
      choices: order.current_option_selections.map { |choice| "#{choice.group_label}: #{choice.option_label}" }, needs_shipping: order.requires_shipping?,
      ordered_at: order.created_at, shipped_at: order.shipped_at, fulfilled_at: order.fulfilled_at }
  end

  def quest(quest)
    { id: quest.id, title: quest.title, description: quest.description, starts_on: quest.starts_on, ends_on: quest.ends_on, difficulty: quest.difficulty,
      reward_coins: quest.reward_coins, goal: quest.goal_key, has_image: quest.image_width.present? }
  end

  def audit_event(event)
    { id: event.id, at: event.created_at, action: event.action, actor: user_ref(event.actor), subject: { type: event.subject_type, id: event.subject_id },
      metadata: event.metadata }
  end
end
