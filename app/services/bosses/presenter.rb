module Bosses
  # Everything the boss card shows, as plain values (no ActiveRecord objects leak into the view).
  #
  #   presenter = Bosses::Presenter.new(user: current_user)           # "today" is the UTC date: a boss week is the same instant for everybody
  #   presenter = Bosses::Presenter.new(user: current_user, today: Date.new(2026, 11, 16))
  #   render "bosses/card", presenter: presenter
  #
  # States:
  #   :in_progress  the boss that is live now (its window has opened and not closed, Boss#window), still standing
  #   :defeated     that boss is down (set once by Bosses::CheckDefeat; it stays on the stage until the next boss spawns, or the end
  #                 of its week when nobody is queued, "the next boss is on its way"), or a boss that ended within
  #                 `afterglow_days` and fell
  #   :escaped      a boss that ended within `afterglow_days` and was not beaten. No penalty
  #   :none         before the first boss, between bosses, after the last
  #
  # Damage is what people SHIP: the coded hours on the ships submitted during the boss week (Bosses::Damage). Coding alone
  # never hurts the boss. Only aggregates about the community are ever exposed (the damage total, how many people coded in the
  # last 24 hours and how many of them shipped, see Bosses::Fighters), plus the CURRENT user's own shipped total.
  # Nobody else's name, avatar, id or damage is read, let alone shown.
  class Presenter
    # Facts the presenter works from. `boss` is nil for :none; `damage` is the community's ship damage in seconds,
    # `user_seconds` the viewer's own ship seconds in the week and `fighters` the people who coded in the last 24 hours
    # (a Bosses::Fighters::Snapshot).
    Facts = Data.define(:today, :boss, :damage, :user_seconds, :fighters, :upcoming_on, :previous_escaped_name)

    # How long after a boss starts a gentle "last week's boss got away" note is shown on the new boss's card.
    PREVIOUS_NOTE_DAYS = 3

    # A card for a made-up boss in a chosen state, for the development page. Nothing is read or written.
    def self.preview(state:, health_percent: 62, today: Date.current)
      hp = 500 * 3600
      boss = Boss.new(name: "Preview boss", art_key: "placeholder", hp_seconds: hp)
      damage = hp - (hp * health_percent.clamp(0, 100) / 100)
      case state.to_sym
      when :in_progress
        boss.assign_attributes(starts_on: today - 2, ends_on: today + 4)
      when :defeated
        boss.assign_attributes(starts_on: today - 2, ends_on: today + 4, defeated_at: Time.current)
        damage = hp + (2 * 3600) + (13 * 60)
      when :escaped
        boss.assign_attributes(starts_on: today - 8, ends_on: today - 1)
      else
        boss = nil
        damage = 0
      end
      new(facts: Facts.new(today: today, boss: boss, damage: damage, user_seconds: (2 * 3600) + (35 * 60),
                           fighters: Fighters::Snapshot.new(circles: [], total: 12, shippers: 4), upcoming_on: (today.next_occurring(:friday) if boss.nil?), previous_escaped_name: nil))
    end

    def self.human_duration(seconds)
      hours, rest = seconds.divmod(3600)
      minutes = rest / 60
      return "less than a minute" if hours.zero? && minutes.zero?

      [ (pluralize(hours, "hour") if hours.positive?), (pluralize(minutes, "minute") if minutes.positive?) ].compact.join(" ")
    end

    def self.pluralize(count, word) = "#{count} #{word}#{'s' unless count == 1}"

    # `now` is the instant the "last 24 hours" are counted back from (tests pass one).
    def initialize(user: nil, today: nil, facts: nil, now: Time.current)
      @user = user
      @now = now
      @facts = facts || gather(user, today || Hours::Days.today("UTC", now: now), now)
    end

    def state
      @state ||= if boss.nil? then :none
      elsif defeated? then :defeated
      elsif week_over? then :escaped
      else :in_progress
      end
    end

    def boss? = !boss.nil?

    def boss_name = boss&.name

    def boss_id = boss&.id

    # The key of the viewer's own circle in this boss's week (a keyed hash, not an id; the page needs it to mark its own circle in a live
    # push, which has nobody marked `you`). nil without a boss or a viewer.
    def own_key = (viewer_key if boss)

    def art_path = boss&.art_path

    # The boss fell and nobody has taken over yet: the words that say so (card, stage and landing). nil in every other state, and
    # once the next boss has spawned (it is on the stage then, and this one is not).
    def next_boss_text = ("The next boss is on its way." if state == :defeated && boss.closed_at.nil? && !week_over?)

    # What a page needs to draw the boss's picture, as plain values for the live payload (JSON cannot use image_tag): the built-in picture
    # goes through the asset pipeline, an uploaded one is served by BossArtsController (its path carries the picture's version).
    def art_payload
      return unless boss

      path, width, height = stage_art
      url = boss.art? ? path : ActionController::Base.helpers.image_path(path)
      { url: url, width: width, height: height, alt: art_alt, cutout: path.start_with?("design/") }
    end

    # The boss's own alt text for an uploaded picture, else the built-in picture's, else "The boss, <name>".
    def art_alt = boss&.art_alt_text

    # What the card draws when the boss has no picture of its own: the placeholder illustration is shown as the designer's
    # cut-out of the same boss (no background), so it can stand on the map. Presentation only; the stored art key is untouched.
    CUTOUT_ART = { "placeholder" => [ "design/boss-weekly.webp", 1000, 965 ] }.freeze

    # [path, width, height] of the picture for the card: the uploaded picture at its own size, else the built-in one.
    def stage_art
      return [ art_path, boss.art_width, boss.art_height ] if boss&.art?

      (boss && CUTOUT_ART[boss.art_key]) || [ art_path, 480, 376 ]
    end

    # Percent of the health that has been dealt (integer floor, 0 to 100) and the same as a fraction.
    def damage_percent = boss ? BossMath.percent(damage, boss.hp_seconds) : 0

    def damage_ratio = boss ? BossMath.ratio(damage, boss.hp_seconds) : 0.0

    # Percent of the health still standing (what the bar shows). A fallen boss is 0 even if a later correction
    # lowered the damage; a boss that is not down never shows 0.
    def health_percent = defeated? ? 0 : 100 - damage_percent

    def health_ratio = defeated? ? 0.0 : 1.0 - damage_ratio

    # The words beside the bar. The percentages are floors, so a boss with a few minutes of damage is still "100%":
    # these say what actually happened instead of "100% left" ("Full health" only before the first second lands).
    def health_text
      if defeated? then "0% left"
      elsif !damage.positive? then "Full health"
      elsif damage_percent.zero? then "Under 1% damage"
      else "#{health_percent}% left"
      end
    end

    def remaining_seconds = defeated? || boss.nil? ? 0 : BossMath.remaining(damage, boss.hp_seconds)

    # "about 190 hours to go": whole hours, truncated (never rounded up), so a boss is never "closer" than it is.
    def hours_to_go_text
      return unless boss? && remaining_seconds.positive?

      hours = remaining_seconds / 3600
      hours.zero? ? "less than an hour to go" : "about #{self.class.pluralize(hours, 'hour')} to go"
    end

    def overkill_seconds = boss ? BossMath.overkill(damage, boss.hp_seconds) : 0

    def overkill_text = (self.class.human_duration(overkill_seconds) if overkill_seconds.positive?)

    # Calendar days left in the boss week including today (1 on the last day); 0 once it is over or when none.
    def days_left = in_week? ? (boss.ends_on - today).to_i + 1 : 0

    def ends_on = boss&.ends_on

    def end_day_name = ends_on&.strftime("%A")

    # The boss spawned before its own week (Bosses::Spawn): its Thursday is not the coming one, so "Thursday" alone would point at the wrong day.
    def early? = boss.present? && today < boss.starts_on

    # "Thursday", and "Thursday 10 December" for an early boss, whose end can be more than a week away.
    def end_day_text = (early? ? ends_on.strftime("%A %-d %B") : end_day_name if ends_on)

    # "Ends Thursday." / "Ends today." / "Ends Thursday 10 December." (an early boss): when the live boss leaves. nil unless it is live and has days left.
    def ends_text = ("Ends #{days_left == 1 ? 'today' : end_day_text}." if state == :in_progress && days_left.positive?)

    # How long a boss that took over early keeps its "X was defeated, Y has appeared" note on the stage for people who were not watching.
    SPAWN_NOTE_FOR = 24.hours

    # For a boss that spawned because the one before it fell, within the last day: who fell and who came, in words a player who missed it can
    # read. nil for every other boss. (The page also says this live, when it happens in front of you: boss_fighters_controller.js.)
    def spawn_note
      return unless state == :in_progress && boss.spawned_at && @now - boss.spawned_at < SPAWN_NOTE_FOR

      fallen = Boss.where(closed_at: boss.spawned_at).pick(:name)
      [ ("#{fallen} was defeated." if fallen), "#{boss.name} has appeared.", ends_text ].compact.join(" ")
    end

    # Said once on the card: the summary already names the end of an early boss, so its "days left" line only counts.
    def days_left_text
      case days_left
      when 0 then nil
      when 1 then "Last day, make it count"
      else early? ? "#{days_left} days left" : "#{days_left} days left, ends #{end_day_name}"
      end
    end

    # The sentence a screen reader (and everyone else) gets with the bar.
    def summary
      case state
      when :in_progress
        [ "#{health_sentence}, #{hours_to_go_text}.", ends_text ].compact.join(" ")
      when :defeated then [ "Boss defeated.", ("Overkill: #{overkill_text}." if overkill_text) ].compact.join(" ")
      when :escaped then "Boss escaped #{escaped_health_phrase}, #{hours_to_go_text}."
      else "No boss right now."
      end
    end

    # Own contribution only: the seconds on the current user's own submitted or approved ships in the boss week (0 when
    # there are none). Coding that has not been shipped is not a hit.
    def contributed_seconds_this_week = @facts.user_seconds

    def contributed_text
      return unless boss?

      seconds = contributed_seconds_this_week
      if seconds.positive?
        "#{week_over? ? "You dealt" : "You've dealt"} #{self.class.human_duration(seconds)} of damage#{' this week' unless week_over? || early?}."
      elsif state == :in_progress
        "Ship a project to land your first hit."
      elsif state == :defeated && !week_over?
        "Ship a project before the week ends to earn the Boss slayer badge." # the boss is down: there is no first hit to land, only the badge
      end
    end

    # Whether the user shipped enough in the boss week to wear the Boss slayer badge (`boss.slayer_seconds` of ship seconds).
    # Only when the boss fell.
    def user_slayer? = state == :defeated && contributed_seconds_this_week >= Config.current.slayer_seconds

    # The boss is down, the user has not earned the badge yet and the week is still on: they can still get it.
    def slayer_still_possible? = state == :defeated && !user_slayer? && in_week?

    # The people drawn around the boss (Bosses::Fighters::Circle, at most Fighters::LIMIT): the ones who shipped first, then the
    # ones who coded the most in the last 24 hours (a rolling day, so they do not all vanish at midnight UTC). The viewer's own
    # circle, when it is among them, is marked `you`.
    def fighters
      @fighters ||= @facts.fighters.circles.map { |circle| circle.for_viewer(viewer_key) }
    end

    # What the dashboard draws: the same circles, plus yours in front of the boss's feet when you have not coded in the last 24 hours (you are always on the
    # stage). Only the page draws it: the live payload stays the people who coded, and boss_fighters_controller.js keeps your circle through a redraw.
    def stage_fighters
      circles = fighters
      @user && boss && circles.none?(&:you) ? [ own_circle, *circles ] : circles
    end

    # The viewer's own circle when they have not coded in the last 24 hours (so Bosses::Fighters has none for them): the same name, color and picture
    # as everybody sees on their profile, no coded time, no hit.
    def own_circle
      row = SlackProfile.for(@user)
      slug = @user.public_slug
      Fighters::Circle.new(key: viewer_key, name: @user.public_name(row), slug: slug, tone: Profiles::Presenter.tone_for(slug), size: 1, tier: :idle, minutes: 0, you: true,
                           avatar: row&.picture_version, slack_id: @user.slack_id.presence)
    end

    # How many people coded at least 15 minutes in the last 24 hours, and how many of them shipped a project into this boss's
    # week in that time. Counts of everybody, not only of the circles drawn.
    def fighter_count = @facts.fighters.total

    def shipper_count = @facts.fighters.shippers

    # Nobody coded in the last day: the stage has no circles (and no visible text; the arena sentence says so for screen readers).
    def quiet? = fighter_count.zero?

    def community_text
      return (state == :in_progress ? "Nobody has coded in the last day. Be the first to hit it." : "Nobody has coded in the last day.") if quiet?

      coded = fighter_count == 1 ? "1 person coded in the last day." : "#{fighter_count} people coded in the last day."
      shipper_count.positive? ? "#{coded} #{shipper_count} of them shipped." : coded
    end

    # The visually hidden sentence in the arena: everything the circles mean, in words, "Nobody has coded in the last day"
    # included when the arena is empty (nothing about it is drawn on the stage).
    def arena_text = [ community_text, contributed_text, outcome_text ].compact_blank.join(" ")

    # The end of the arena sentence that is the same for everyone: how the boss's week went.
    def outcome_text
      [ ("Boss defeated." if state == :defeated), ("The boss got away this week." if state == :escaped) ].compact.join(" ").presence
    end

    # Everything the live stage redraws from (GET /boss/fighters, boss_fighters_controller.js), as plain values. Only the public
    # bits of a circle: no id, no email, no real name, no exact minutes. `damage_text` is the viewer's own total.
    def live_payload
      { state: state, boss_id: boss&.id, boss_name: boss_name, art: art_payload, health_percent: health_percent, health_text: health_text, summary: summary,
        damage_text: contributed_text, next_boss_text: next_boss_text, ends_text: ends_text, own_key: own_key, arena_text: arena_text, total: fighter_count, shippers: shipper_count,
        fighters: fighters.map { |circle| circle_payload(circle) } }
    end

    # What is pushed to EVERY open dashboard (Bosses::Live, BossStageChannel): live_payload without anything about the viewer. Build it with
    # `user: nil`, so no circle is marked `you` and nobody's own total is read. The viewer's own sentence (`damage_text`) is not in it; the page
    # keeps its own and puts it back into the arena sentence from `community_text` and `outcome_text`, which are the parts that are the same for
    # everyone. `boss_id` says which boss it is about (a page that shows another one swaps to this one, picture included: that is how a
    # spawn reaches every open page), `damage_percent` is the part of the health dealt.
    def public_payload
      { state: state, boss_id: boss&.id, boss_name: boss_name, art: art_payload, health_percent: health_percent, damage_percent: damage_percent, health_text: health_text,
        summary: summary, community_text: community_text, outcome_text: outcome_text, next_boss_text: next_boss_text, ends_text: ends_text, total: fighter_count, shippers: shipper_count,
        fighters: fighters.map { |circle| circle_payload(circle) } }
    end

    # In :none, when the next boss arrives (a Date) if one is scheduled.
    def upcoming_on = @facts.upcoming_on

    def upcoming_text = (upcoming_on && "The next boss arrives #{upcoming_on.strftime('%A %-d %B')}.")

    # The boss that just ended without falling, while this week's boss is new (nil otherwise).
    def previous_escaped_name = @facts.previous_escaped_name

    private

    def boss = @facts.boss

    def damage = @facts.damage

    def today = @facts.today

    # The viewer's own circle key in this boss's week (nil without a viewer).
    def viewer_key = (Fighters.key_for(@user.id, boss) if @user)

    def circle_payload(circle)
      { key: circle.key, name: circle.name, title: circle.title, initial: circle.initial, tone: circle.tone, size: circle.size, tier: circle.tier.to_s, path: circle.path, avatar_url: circle.avatar_url,
        you: circle.you, label: circle.label, detail: circle.detail, status: circle.status, hint: circle.hint, motion: circle.motion }
    end

    def defeated? = boss.present? && (boss.defeated_at.present? || BossMath.defeated?(damage, boss.hp_seconds))

    # Today is within the boss's days: from the day it started (an early boss, the day it spawned) to its Thursday.
    def in_week? = boss.present? && boss.occupied_from <= today && today <= boss.ends_on

    def week_over? = boss.present? && today > boss.ends_on

    def health_sentence
      if !damage.positive? then "Boss at full health, no hits yet#{' this week' unless early?}"
      elsif damage_percent.zero? then "Boss has taken under 1% damage"
      else "Boss at #{health_percent}% health"
      end
    end

    def escaped_health_phrase
      if !damage.positive? then "at full health"
      elsif damage_percent.zero? then "after under 1% damage"
      else "with #{health_percent}% health left"
      end
    end

    def gather(user, today, now)
      boss = Current.stage_boss(today: today, now: now)
      return empty_facts(today, now) unless boss

      Facts.new(today: today, boss: boss, damage: Damage.for(boss),
                user_seconds: (user ? Damage.for_user(boss, user) : 0),
                fighters: Fighters.call(boss, now: now), upcoming_on: nil,
                previous_escaped_name: previous_escaped_name_for(boss, today))
    end

    def empty_facts(today, now)
      Facts.new(today: today, boss: nil, damage: 0, user_seconds: 0, fighters: Fighters.call(nil, now: now),
                upcoming_on: Boss.where(starts_on: (today + 1)..).minimum(:starts_on), previous_escaped_name: nil)
    end

    def previous_escaped_name_for(boss, today)
      return unless today >= boss.occupied_from && today < boss.occupied_from + PREVIOUS_NOTE_DAYS

      previous = Boss.without_art_content.find_by(ends_on: boss.starts_on - 1)
      previous.name if previous && previous.defeated_at.nil? && !BossMath.defeated?(Damage.for(previous), previous.hp_seconds)
    end
  end
end
