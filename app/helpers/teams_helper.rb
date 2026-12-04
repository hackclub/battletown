module TeamsHelper
  # "5" for 500 basis points, "2.5" for 250.
  def team_bonus_percent_text(config = Teams::Config.current) = format("%g", config.bonus_bps / 100.0)

  # What a crewmate sees of someone: their display name and nothing else.
  def crew_member_name(user) = user.display_name.presence || "A Battletown member"

  def crew_time(time) = time.utc.strftime("%-d %b %H:%M UTC")

  def crew_coins(amount) = "#{number_with_delimiter(amount)} #{amount == 1 ? 'coin' : 'coins'}"

  # The circle keys of the person's crewmates (and their own) for the boss on the stage: those circles open the crew pop-up, so a full crew, which has no "+"
  # places, still has a way in. [] while the flag is off or without a crew.
  def crew_stage_keys(presenter, user = current_user)
    return [] unless user && Features.enabled?(:team)

    team_id = TeamMembership.where(user_id: user.id).pick(:team_id)
    team_id ? presenter.crew_keys(TeamMembership.where(team_id: team_id).pluck(:user_id)) : []
  end

  # The most empty "+" crew slots drawn on the dashboard ground beside the player (the stage stays calm; the pop-up says the rest).
  CREW_SLOTS_SHOWN = 2

  # How many "+" slots the stage shows: none while the flag is off or the person cannot invite (cooling down after leaving), else the open places in
  # their crew (a person with no crew would start one), at most CREW_SLOTS_SHOWN.
  def crew_stage_slots(user = current_user)
    return 0 unless user && Features.enabled?(:team)
    return 0 if !TeamMembership.exists?(user_id: user.id) && TeamCooldown.where(user_id: user.id).where("left_at > ?", Time.current - Teams::Config.current.leave_cooldown_seconds).exists?

    [ Teams::Invites.open_slots(user), CREW_SLOTS_SHOWN ].min.clamp(0, CREW_SLOTS_SHOWN)
  end
end
