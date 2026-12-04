module Teams
  # The two ways into a crew besides the first member starting it (flag `team`; Teams::Crew still makes and seats members):
  #
  #   personal invite  A crew member picks one person. `invite!` makes a TeamInvite bound to that person (their user), with its own
  #                    random token and expiry (`personal_invite_ttl_days`). Only that person can use it (`accept_personal!`: anyone else,
  #                    signed in or not, gets NotForYou and the invite stays unused), and using it joins at once, with no approval.
  #   general link     The crew's own invite_token (the link "Copy link" gives). Opening it does not join: `request_join!` makes a
  #                    TeamJoinRequest, and any member of the crew answers it with `decide!`, in the app or from the Slack DM the crew's
  #                    founder gets (a signed link to a confirm page: the app's Slack bot has chat:write only, so no buttons).
  #
  # The first invite from a person with no crew starts their crew (Crew.create!). Everything runs under the user row lock and then the crew
  # lock, like Crew, so a full crew can never be overfilled. A full crew refuses personal invites, requests and accepts, with a sentence.
  module Invites
    class NotForYou < Crew::Error; end
    class CannotInvite < Crew::Error; end
    class TooMany < Crew::Error; end
    class AlreadyAnswered < Crew::Error; end

    module_function

    # The crew the person is in (or nil) without locking anything.
    def crew_of(user) = TeamMembership.find_by(user_id: user.id)&.team

    # How many more people the person's crew has room for (a person with no crew would start one with room for max_size - 1).
    def open_slots(user, config: Config.current)
      size = TeamMembership.where(team_id: TeamMembership.where(user_id: user.id).select(:team_id)).count
      config.max_size - [ size, 1 ].max
    end

    # A personal invite from `inviter` to `invitee`. Reuses the inviter's still-open invite to the same person (so pressing the button twice
    # gives the same link). Raises a Crew::Error with a friendly sentence when it cannot be made.
    def invite!(inviter:, invitee:, now: Time.current, config: Config.current)
      Crew.ensure_enabled!
      raise CannotInvite, "You cannot invite yourself." if inviter.id == invitee.id
      raise CannotInvite, "They are not on Battletown yet." unless invitee.onboarded?
      raise CannotInvite, "They are already in a crew." if TeamMembership.exists?(user_id: invitee.id)
      raise TooMany, "That is a lot of invites in a short time. Try again a little later." if recent_invites(inviter, now) >= config.invites_per_hour

      inviter.with_lock do
        membership = TeamMembership.find_by(user_id: inviter.id)
        team = membership ? Team.lock.find(membership.team_id) : Crew.create!(user: inviter, now: now, config: config)
        raise Crew::Full, "Your crew is full (#{config.max_size} people)." if team.memberships.count >= config.max_size

        TeamInvite.open.find_by(team_id: team.id, inviter_id: inviter.id, invitee_id: invitee.id) ||
          TeamInvite.create!(team: team, inviter: inviter, invitee: invitee, token: Team.new_token, expires_at: now + config.personal_invite_ttl_seconds)
      end
    end

    # The crew's general link for the person's own crew, starting a crew when they have none.
    def general_link_team!(user, now: Time.current, config: Config.current)
      Crew.ensure_enabled!
      user.with_lock do
        membership = TeamMembership.find_by(user_id: user.id)
        team = membership ? Team.lock.find(membership.team_id) : Crew.create!(user: user, now: now, config: config)
        team.update!(invite_token: Team.new_token, invite_expires_at: now + config.invite_ttl_seconds) unless team.invite_active?(now)
        team
      end
    end

    # The invite for a token from a link, or nil (malformed tokens never touch the database).
    def find_invite(token)
      return unless token.is_a?(String) && token.match?(Team::TOKEN_FORMAT)

      TeamInvite.includes(:team, :inviter, :invitee).find_by(token: token)
    end

    # Joins `user` through their personal invite. The invitee only; immediate.
    def accept_personal!(user:, token:, now: Time.current, config: Config.current)
      Crew.ensure_enabled!
      found = find_invite(token)
      raise Crew::InviteInvalid, "This invite does not work any more. Ask your buddy for a new one." unless found&.active?(now)
      raise NotForYou, "This invite is for someone else." unless found.invitee_id == user.id

      user.with_lock do
        invite = TeamInvite.lock.find(found.id)
        raise Crew::InviteInvalid, "This invite does not work any more. Ask your buddy for a new one." unless invite.active?(now)

        team = Team.lock.find(invite.team_id)
        Crew.seat!(user: user, team: team, now: now, config: config)
        invite.update!(accepted_at: now)
        team
      end
    end

    # Someone opened the crew's general link: asks to join (nothing is joined yet). The same person asking twice gets the same request.
    def request_join!(user:, token:, now: Time.current, config: Config.current)
      Crew.ensure_enabled!
      user.with_lock do
        team = Crew.find_by_token(token)&.then { |found| Team.lock.find_by(id: found.id) }
        raise Crew::InviteInvalid, "This invite link does not work any more. Ask your buddy for a new one." unless team&.invite_active?(now)
        raise Crew::AlreadyInCrew, "You are already in a crew. Leave it first to join another." if TeamMembership.exists?(user_id: user.id)

        Crew.send(:cooldown!, user, now, config)
        raise Crew::Full, "This crew is full (#{config.max_size} people)." if team.memberships.count >= config.max_size

        existing = TeamJoinRequest.pending.find_by(team_id: team.id, user_id: user.id)
        return renew(existing, now, config) if existing&.expired?(config, now)
        return existing if existing

        open = TeamJoinRequest.pending.where(user_id: user.id).where("created_at > ?", now - config.request_ttl_seconds).count
        raise TooMany, "You already asked to join #{open} crews. Wait for an answer first." if open >= config.open_requests_per_person

        request = TeamJoinRequest.create!(team: team, user: user, created_at: now, updated_at: now)
        announce(request)
        request
      end
    end

    # A member accepts or declines. The first answer wins; an accept seats the person now (and checks the crew is not full).
    def decide!(request:, by:, accept:, now: Time.current, config: Config.current)
      Crew.ensure_enabled!
      request.user.with_lock do
        current = TeamJoinRequest.lock.find(request.id)
        raise AlreadyAnswered, "This request was already answered." unless current.pending?
        raise Crew::InviteInvalid, "This request is too old. Ask them to open the link again." if current.expired?(config, now)

        team = Team.lock.find(current.team_id)
        raise Crew::NotInCrew, "Only people in this crew can answer this." unless TeamMembership.exists?(user_id: by.id, team_id: team.id)

        Crew.seat!(user: current.user, team: team, now: now, config: config, whose: :them) if accept
        current.update!(status: accept ? "accepted" : "declined", decided_by: by, decided_at: now)
        current
      end
    end

    # The open requests of the crew the person is in, newest first, each with who asked.
    def pending_requests_for(user, config: Config.current, now: Time.current)
      team_id = TeamMembership.where(user_id: user.id).pick(:team_id)
      return TeamJoinRequest.none unless team_id

      TeamJoinRequest.pending.where(team_id: team_id).where("team_join_requests.created_at > ?", now - config.request_ttl_seconds)
                     .includes(:user).order(created_at: :desc, id: :desc)
    end

    # The request a person made to a crew by its general link, if still open (the "waiting for ..." page).
    def pending_request_of(user, team, config: Config.current, now: Time.current)
      TeamJoinRequest.pending.where(team_id: team.id, user_id: user.id).where("created_at > ?", now - config.request_ttl_seconds).first
    end

    # The text copied for the invitee: the configured message with their first name, their personal link and the bonus.
    def message_for(invite, link:, config: Config.current)
      name = invite.invitee.public_name.to_s.split.first.presence || "there"
      config.invite_message.gsub(/\{(name|link|percent)\}/) do
        { "name" => name, "link" => link, "percent" => format("%g", config.bonus_bps / 100.0) }.fetch(Regexp.last_match(1))
      end
    end

    # The Slack profile page of the invitee (it has the Message button): the same address the stage's circles use.
    def slack_url(user)
      Bosses::Fighters::SLACK_PROFILE_URL + user.slack_id if user.slack_id.to_s.match?(/\A[A-Z0-9]{6,20}\z/)
    end

    def recent_invites(inviter, now) = TeamInvite.where(inviter_id: inviter.id).where("created_at > ?", now - 1.hour).count

    def renew(request, now, config)
      request.update!(created_at: now, updated_at: now)
      announce(request)
      request
    end

    # Tell the crew's founder (a Slack DM with a link to the confirm page). Never raises: a problem here cannot break the request.
    def announce(request)
      ActiveSupport::Notifications.instrument("crew_join_requested.battletown", request_id: request.id)
    end
    private_class_method :recent_invites, :renew, :announce
  end
end
