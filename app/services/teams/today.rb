module Teams
  # Who in the signed-in person's crew has coded today, for the dashboard. A yes or no per crewmate, never minutes, coins or anything
  # else about them (the crew page's promise: names only, plus this one yes or no). "Coded" is the same test the crew bonus pays on:
  # at least Hours::Config#active_seconds counted seconds on that person's own local date, simulated staff time left out (Teams::PayShip).
  # Nil when the `team` flag is off. `in_crew?` is false for someone with no crew (the card then offers to start one).
  class Today
    Member = Data.define(:name, :you, :coded)

    attr_reader :team, :members, :max_size, :bonus_bps

    def self.for(user, now: Time.current, config: Config.current)
      return unless Features.enabled?(:team)

      membership = TeamMembership.includes(:team).find_by(user_id: user.id)
      return new(team: nil, members: [], config: config) unless membership

      threshold = Hours::Config.current.active_seconds
      rows = TeamMembership.where(team_id: membership.team_id).includes(:user).order(:joined_at, :id).map do |row|
        mate = row.user
        date = Hours::Days.today(mate, now: now)
        coded = Hours::Totals.seconds_by_date(mate, date..date, simulated: false).fetch(date, 0) >= threshold
        Member.new(name: mate.display_name.presence || "A crewmate", you: mate.id == user.id, coded: coded)
      end
      new(team: membership.team, members: rows, config: config)
    end

    def initialize(team:, members:, config:)
      @team = team
      @members = members
      @max_size = config.max_size
      @bonus_bps = config.bonus_bps
    end

    def in_crew? = !team.nil?

    def size = members.size

    def full? = size >= max_size

    def me = members.find(&:you)

    def mates = members.reject(&:you)

    def coded_today? = !!me&.coded

    # Unlocked today when at least one OTHER crewmate has coded (it pays on the days you code too).
    def unlocked? = mates.any?(&:coded)

    # You have coded and nobody else has yet: the moment to tell a buddy.
    def waiting_on_crewmates? = in_crew? && size >= 2 && coded_today? && !unlocked?
  end
end
