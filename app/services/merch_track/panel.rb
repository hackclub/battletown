module MerchTrack
  # What the dashboard card shows: this week's Status (the event week holding today), plus how many OTHER weeks have an earned reward still
  # waiting to be claimed. nil before the event starts or when this week has no item. Only the person's own numbers.
  class Panel
    attr_reader :status, :waiting

    def self.for(user, today:, now: Time.current, config: Config.current)
      week = Game::Weeks.current(today)
      return unless Track.item_for(week, config: config) # nil before week 1 and past the list

      new(Status.for(user, week, now: now, config: config), waiting_count(user, today, week, now, config))
    end

    # Weeks already started (other than the one shown) that are earned and not claimed yet.
    def self.waiting_count(user, today, shown, now, config)
      weeks = Track.weeks(config: config, today: today).map(&:week).select { |week| week.starts_on <= today && week.starts_on != shown.starts_on }
      return 0 if weeks.empty?

      claimed = MerchClaim.where(user_id: user.id, week_starts_on: weeks.map(&:starts_on)).pluck(:week_starts_on)
      weeks.count { |week| claimed.exclude?(week.starts_on) && Progress.for(user, week, now: now, config: config).earned? }
    end
    private_class_method :waiting_count

    def initialize(status, waiting)
      @status = status
      @waiting = waiting
    end

    def waiting_text = "#{waiting} #{waiting == 1 ? 'reward is' : 'rewards are'} waiting from earlier weeks."
  end
end
