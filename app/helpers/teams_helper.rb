module TeamsHelper
  # "5" for 500 basis points, "2.5" for 250.
  def team_bonus_percent_text(config = Teams::Config.current) = format("%g", config.bonus_bps / 100.0)

  # What a teammate sees of someone: the name every other player sees (PublicProfile#public_name), never the real name Hack Club Auth gives.
  def crew_member_name(user) = user.public_name

  # Said under the invite link, so nobody sends a link without knowing it stops working.
  def team_link_expiry_text(expires_at) = "This link expires in #{distance_of_time_in_words(Time.current, expires_at)}."

  # How long a new link works, in words: "3 days".
  def team_link_lifetime_text(config = Teams::Config.current) = distance_of_time_in_words(config.invite_ttl_seconds)

  def crew_time(time) = time.utc.strftime("%-d %b %H:%M UTC")

  def crew_coins(amount) = "#{number_with_delimiter(amount)} #{amount == 1 ? 'coin' : 'coins'}"

  # The user ids of the person's crew in the order they joined (their own among them); [] while the flag is off or without a team.
  def crew_user_ids(user = current_user)
    return [] unless user && Features.enabled?(:team)

    (@crew_user_ids ||= {})[user.id] ||= load_crew_user_ids(user)
  end

  private def load_crew_user_ids(user)
    team_id = TeamMembership.where(user_id: user.id).pick(:team_id)
    team_id ? TeamMembership.where(team_id: team_id).order(:created_at, :id).pluck(:user_id) : []
  end

  # The circle keys of the person's teammates (and their own) for the boss on the stage: those circles open the team pop-up, so a full team, which has no "+"
  # places, still has a way in. [] while the flag is off or without a team.
  def crew_stage_keys(presenter, user = current_user)
    presenter.crew_keys(crew_user_ids(user))
  end

  # How many "+" places the stage shows beside you: none while the flag is off or the person cannot invite (cooling down after leaving), else every open place in
  # their team (a person with no crew would start one). They stand right after your teammates (dashboard/_stage).
  def crew_stage_slots(user = current_user)
    return 0 unless user && Features.enabled?(:team)
    return 0 if !TeamMembership.exists?(user_id: user.id) && TeamCooldown.where(user_id: user.id).where("left_at > ?", Time.current - Teams::Config.current.leave_cooldown_seconds).exists?

    Teams::Invites.open_slots(user).clamp(0, STAGE_CREW_PLACES)
  end

  # The places beside you on the ground (c1 to c4, dashboard.css): your team first, then the "+" places. A team holds at most five people, you and four more.
  STAGE_CREW_PLACES = 4

  # The place the one "+" stands in: the next team place (c1 and c2 are the first two, odd places on the left and even on the right), unless the left already has more things
  # than the right, then the place beside it on the right, so the two sides never differ by more than one (Armand, 2026-12-17: both sides alike). boss_fighters_controller.js does
  # the same sum when the crowd changes. The team places stay filled in order; only the "+" skips one.
  def crew_slot_place(crew_size, others_size)
    place = crew_size + 1
    left = ((others_size + 1) / 2) + ((crew_size + 1) / 2)
    right = (others_size / 2) + (crew_size / 2)
    place.odd? && place < STAGE_CREW_PLACES && left > right ? place + 1 : place
  end
end
