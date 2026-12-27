module Bosses
  # Pushes the boss stage to every open dashboard (BossStageChannel, boss_live_controller.js) so a ship, a change in who is fighting or the
  # boss falling shows within seconds instead of at the next 30-second poll. The poll stays: it is the fallback whenever the socket is down
  # or the kill switch is on (Flipper `live_updates_paused`, ON means paused: every page is told and goes back to asking).
  #
  #   Bosses::Live.ship_submitted(ship, defeated: true)   # Ships::Submit, after its transaction has committed
  #   Bosses::Live.hours_changed                          # HourEntry after_commit: coded time arrived, so the fighters may have changed
  #
  # What goes out is Presenter#public_payload on ONE stream for the stage ("boss_stage"), whichever boss is on it: only what the stage already
  # shows to every signed-in player, with nobody marked `you` and no personal sentence. Each page keeps its own plan, ship button and totals.
  # One stream, not one per boss, so when a boss falls and the next one spawns (Bosses::Assign, Bosses::Spawn: the same transaction) every open
  # page hears about the new boss on the connection it already has: the payload carries the boss's id, name and picture and the page swaps
  # (boss_fighters_controller.js). A defeat sends ONE message, about the successor.
  #
  # Coalescing: at most one broadcast per THROTTLE per boss (a cache lock, shared by every process and replica, because the hours sync can
  # credit hundreds of people in seconds). A change that arrives inside the window is not lost: it marks the boss dirty and schedules ONE
  # trailing broadcast TRAILING_DELAY later (BroadcastBossStageJob), which carries everything that changed meanwhile. A defeat skips the
  # lock (it is rare and everybody wants to see it). The trailing job is scheduled for the boss that was live then, and that boss may have fallen
  # before it runs: it publishes whichever boss is live NOW, so a pending update is never lost across a spawn. A process that ends before its
  # trailing job runs (the hourly sync task) flushes it itself with `flush_pending`.
  #
  # The broadcast carries the health bar's lighter "if everyone shipped now" segment (Presenter#preview): one aggregate shared by everybody
  # and cached, never per viewer (Bosses::Preview).
  #
  # Nothing here is ever allowed to break what called it: a failure is logged by class name only and announced as
  # "boss_live_failed.battletown"; the ship, the credit and the sync carry on.
  module Live
    THROTTLE = 5.seconds
    TRAILING_DELAY = 6.seconds
    # How long a "changes are waiting" mark lasts if its job never runs (a restart): afterwards the next change schedules a new one.
    DIRTY_FOR = 10.seconds
    PAUSED_MESSAGE = { type: "paused" }.freeze

    module_function

    # Live updates are on unless the kill switch is.
    def enabled? = !Features.enabled?(:live_updates_paused)

    STREAM = "boss_stage".freeze

    # The one stream every page listens to (the argument is kept for the callers that name a boss; it is ignored).
    def stream_for(_boss = nil) = STREAM

    # The boss the stage shows now: the one that is live (nil only on an empty database). Same choice as Bosses::Presenter.
    def current_boss = Current.live

    # A ship was submitted (and `defeated`: that submission brought the boss down). Its hours just left the pool the health bar's lighter segment
    # (Bosses::Preview) adds up, so that figure is dropped first: the broadcast must not count them twice, as unshipped and as damage. The boss the
    # ship hit and the one that is live now are both forgotten (a defeat makes them two). The hourly sync (`hours_changed`) leaves it to the TTL.
    def ship_submitted(ship, defeated: false)
      return unless ship&.submitted_at

      Preview.forget(ship.boss_id) if ship.boss_id
      Preview.forget(current_boss) if current_boss
      changed(force: defeated)
    rescue StandardError => error
      failed(error)
    end

    # A boss was spawned by something other than a ship (the hourly safety net, the admin's Start button, the cutover): every page swaps to it now.
    def spawned(_boss = nil)
      boss = current_boss
      return unless boss

      Rails.cache.delete(LandingHelper::BOSS_CACHE_KEY)
      lock(boss)
      publish(boss)
    rescue StandardError => error
      failed(error)
    end

    # Coded time was written to the ledger: the people fighting may be other people now.
    def hours_changed = changed

    # Something on the stage changed: broadcast it now, or, inside the throttle window, once more a moment later.
    def changed(force: false)
      boss = current_boss
      return unless boss

      if force
        Rails.cache.delete(LandingHelper::BOSS_CACHE_KEY) # a defeat or a spawn: the landing page's boss bar (cached for a minute) must follow
        lock(boss)
        publish(boss)
      elsif lock(boss, only_if_free: true)
        publish(boss)
      else
        defer(boss)
      end
    rescue StandardError => error
      failed(error)
    end

    # The trailing broadcast (BroadcastBossStageJob). `boss_id` is the boss the change was marked on; if it has fallen since, the live boss
    # is the one that goes out (its successor), because the stage shows that one now.
    def flush(boss_id)
      boss = current_boss
      return unless boss

      Rails.cache.delete(dirty_key(boss_id))
      Rails.cache.delete(dirty_key(boss))
      lock(boss)
      publish(boss)
    rescue StandardError => error
      failed(error)
    end

    # For a process that is about to end (lib/tasks/hackatime.rake): send what is waiting for its trailing job, then let the write queue of the
    # cable adapter drain, which Solid Cable fills on a background thread.
    def flush_pending
      boss = current_boss
      flush(boss.id) if boss && Rails.cache.read(dirty_key(boss))
      ActionCable.server.pubsub.shutdown
    rescue StandardError => error
      failed(error)
    end

    # Sends the stage as it is now (or, with the kill switch on, tells the pages to go back to polling).
    def publish(boss)
      unless enabled?
        ActionCable.server.broadcast(STREAM, PAUSED_MESSAGE)
        return
      end

      now = Time.current
      Fighters.forget_for(boss, now: now) # the broadcast must not repeat a snapshot cached up to 20 seconds ago
      payload = Presenter.new(user: nil, now: now).public_payload
      ActionCable.server.broadcast(STREAM, payload.merge(at: (now.to_f * 1000).to_i)) if payload[:boss_id]
    end

    # true for the one caller that takes the window (or, without `only_if_free`, always: it just starts a new window).
    def lock(boss, only_if_free: false)
      only_if_free ? Rails.cache.write(lock_key(boss), 1, unless_exist: true, expires_in: THROTTLE) : Rails.cache.write(lock_key(boss), 1, expires_in: THROTTLE)
    end

    # Marks the boss dirty and schedules the trailing broadcast, once per window.
    def defer(boss)
      return unless Rails.cache.write(dirty_key(boss), 1, unless_exist: true, expires_in: DIRTY_FOR)

      BroadcastBossStageJob.set(wait: TRAILING_DELAY).perform_later(boss.id)
    end

    def lock_key(boss) = "bosses/live/lock/#{boss.id}"

    # `boss` is a Boss or a boss id.
    def dirty_key(boss) = "bosses/live/dirty/#{boss.respond_to?(:id) ? boss.id : boss}"

    def failed(error)
      Rails.logger.error("bosses.live failed error=#{error.class}")
      ActiveSupport::Notifications.instrument("boss_live_failed.battletown", error_class: error.class.name)
      nil
    end
    private_class_method :lock, :defer, :lock_key, :dirty_key, :failed
  end
end
