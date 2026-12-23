module DevSimulator
  # What the panel shows after every action: aggregates only (a boss, sums and counts, the people who coded and shipped in the last
  # 24 hours), never a name or an id. `last` is the counts of the action that just ran (merged in by the controller), nil for a
  # plain refresh.
  #
  # The boss numbers (the health words, HP left, the damage multiplier in force right now) and the headcounts come from the same presenter as
  # the dashboard stage, so the page and the panel always say the same thing. `damage_hp` is what the ships dealt, each at the multiplier it
  # was stamped with.
  class Status
    def self.call(**args) = new(**args).call

    def initialize(user:, last: nil, now: Time.current)
      @user = user
      @last = last
      @now = now
    end

    def call
      DevSimulator.check_local_database!
      {
        boss: boss_numbers,
        players: DevSimulator.players.count,
        people_coded: presenter.fighter_count,
        people_shipped: presenter.shipper_count,
        simulated_minutes_24h: HourEntry.where(user_id: sim_ids).where("recorded_at > ?", @now - Bosses::Fighters::WINDOW).sum(:seconds) / 60,
        simulated_ships_on_boss: boss ? Bosses::Damage.ships_in(boss).where(user_id: sim_ids).count : 0,
        last: @last
      }
    end

    private

    def sim_ids = DevSimulator.players.select(:id)

    def presenter = @presenter ||= Bosses::Presenter.new(user: @user, now: @now)

    # The boss taking hits now (what the damage is counted for); nil only before the chain has started.
    def boss = @boss ||= Bosses::Current.live

    def boss_numbers
      return unless presenter.boss?

      { name: presenter.boss_name, state: presenter.state.to_s, hp: presenter.hp_total, hp_left: presenter.hp_left,
        damage_hp: Bosses::BossMath.to_hp(Bosses::Damage.for(boss)), multiplier: "#{presenter.hp_per_hour} HP an hour",
        health_percent: presenter.health_percent, health_text: presenter.health_text, summary: presenter.summary, community_text: presenter.community_text }
    end
  end
end
