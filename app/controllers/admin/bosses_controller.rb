module Admin
  # The boss chain for staff (/admin/bosses): the live boss, what the next one will get, the warnings, and the history. There is exactly one
  # live boss and the next appears the moment it is defeated, so nothing here is scheduled: staff do not add, edit or delete a boss (a boss
  # row is frozen when it spawns). They steer the chain through three lists that each have their own page: the picture library
  # (Admin::BossImagesController), the name list (Admin::BossNamesController) and the "next boss" settings (Admin::BossSettingsController).
  #
  # The one write here is "Start the chain", offered only when no boss is live (an empty database, or a chain that somehow ended without a
  # successor). It goes through the same Bosses::Spawn.ensure_live as the hourly safety net, so two admins pressing it at once, or the hourly
  # job at the same moment, still make exactly one boss; the audit row is written in the same transaction (Bosses::Start).
  #
  # Aggregate numbers only: never a player's name. List queries leave the picture bytes out (the Boss -> BossImage association is loaded
  # without them).
  class BossesController < BaseController
    HISTORY_PER_PAGE = 25

    def index
      @settings = BossSetting.current
      @typed_setting = flash[:typed_boss_setting].presence
      @live = Bosses::Current.live
      @images_total = BossImage.count
      @images_enabled = BossImage.eligible.count
      @names_total = BossName.count
      load_live_facts if @live
      @pager = AdminPager.new(total: Boss.count, page: params[:page], per: HISTORY_PER_PAGE)
      @history = @pager.apply(Boss.recent_first.includes(:boss_image)).to_a
      @history_damage = damage_by_boss(@history)
    end

    def create
      started = Bosses::Start.call(actor: current_user) # locks the staff member's user row before the chain lock: see Bosses::Start

      if started
        Bosses::Live.spawned(started) # every open dashboard swaps to it now; never fails the save that has committed
        redirect_to admin_bosses_path, notice: "The chain has started: #{started.name} is live.", status: :see_other
      else
        redirect_to admin_bosses_path, alert: "A boss is already live, so there was nothing to start.", status: :see_other
      end
    rescue Bosses::Chain::Busy # a defeat was being recorded and held the chain lock past its timeout: nothing was written, so pressing Start again is safe
      redirect_to admin_bosses_path, alert: "The boss chain is busy for a moment. Try again in a few seconds.", status: :see_other
    end

    private

    # The numbers for the live boss card: its damage in HP, the multiplier in force this moment (its own base times the activity bonus the
    # previous week earned), last week's shipped hours, and how many hours it would still take at that rate. All derived, nothing stored.
    def load_live_facts
      now = Time.current
      @damage = Bosses::Damage.for(@live)
      @hp_left_seconds = Bosses::BossMath.remaining(@damage, @live.hp_seconds)
      @unrecorded_defeat = Bosses::BossMath.defeated?(@damage, @live.hp_seconds) # the kill's own transaction failed; the next ship or the hourly job records it
      @last_week_seconds = Bosses::Multiplier.last_week_seconds(now)
      @bonus_milli = Bosses::Multiplier.bonus_milli(@last_week_seconds)
      @multiplier_milli = Bosses::Multiplier.for(@live, at: now)
      @hours_to_defeat = @hp_left_seconds * 1000.0 / @multiplier_milli / 3600
    end

    # Damage in HP-seconds for each boss on the page, in one grouped query. The same floor as Bosses::Damage.for (the sum, then / 1000).
    def damage_by_boss(bosses)
      totals = Ship.where(status: Ship::WINDOW_STATUSES, boss_id: bosses.map(&:id)).group(:boss_id).sum(Arel.sql(Bosses::Damage::WEIGHTED))
      bosses.to_h { |boss| [ boss.id, Bosses::BossMath.damage(totals.fetch(boss.id, 0).to_i / 1000) ] }
    end
  end
end
