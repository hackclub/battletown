module Bosses
  # Everything the boss stage shows, as plain values (no ActiveRecord objects leak into the view).
  #
  #   presenter = Bosses::Presenter.new(user: current_user)
  #   render "dashboard/stage", d: ...   # the stage reads presenter.health_percent, presenter.hp_text, ...
  #
  # States:
  #   :in_progress  there is a live boss (Bosses::Current.live), taking hits
  #   :none         no boss exists (an empty database before the first one is seeded). Defensive: a boss that has taken enough damage to fall is
  #                 defeated and replaced in the SAME transaction (Bosses::Assign, Bosses::CheckDefeat), so a fallen boss never rests on the stage
  #
  # Damage is what people SHIP: the coded hours on the ships submitted to this boss, each times the multiplier it was stamped with
  # (Bosses::Damage), in HP-seconds. Coding alone never hurts the boss. A boss that sits at 100% damage unrecorded (its defeat transaction failed
  # and nothing has healed it yet) reads as 0 HP left, never as a negative. Only aggregates about the community are ever exposed (the damage, how
  # many people coded in the last 24 hours and how many of them shipped, see Bosses::Fighters), plus the CURRENT user's own shipped total.
  # Nobody else's name, avatar, id or damage is read, let alone shown.
  class Presenter
    # Facts the presenter works from. `boss` is nil for :none; `damage` is the community's damage to it in HP-seconds, `user_seconds` the viewer's
    # own damage to it in HP-seconds and `fighters` the people who coded in the last 24 hours (a Bosses::Fighters::Snapshot).
    Facts = Data.define(:boss, :damage, :user_seconds, :fighters)

    # What the card draws when the boss has no picture of its own: the placeholder illustration is shown as the designer's cut-out of the same
    # boss (no background), so it can stand on the map. Presentation only: [path, width, height].
    CUTOUT_ART = [ "design/boss-weekly.webp", 1000, 965 ].freeze

    # How long a boss that took over keeps its "X was defeated, Y has appeared" note on the stage for people who were not watching.
    SPAWN_NOTE_FOR = 24.hours

    # 10_000 thousandths as "10", 13_500 as "13.5", 3_666 as "3.666": a rate as people write it, with no trailing zeros.
    def self.rate_text(milli)
      whole, fraction = milli.divmod(1000)
      fraction.zero? ? whole.to_s : "#{whole}.#{fraction.to_s.rjust(3, '0').sub(/0+\z/, '')}"
    end

    # `now` is the instant the "last 24 hours" are counted back from and the multiplier is read at (tests pass one).
    def initialize(user: nil, facts: nil, now: Time.current)
      @user = user
      @now = now
      @facts = facts || gather(user, now)
    end

    def state = boss.nil? ? :none : :in_progress

    def boss? = !boss.nil?

    def boss_name = boss&.name

    def boss_id = boss&.id

    # The key of the viewer's own circle for this boss (a keyed hash, not an id; the page needs it to mark its own circle in a live push, which
    # has nobody marked `you`). nil without a boss or a viewer.
    def own_key = (viewer_key if boss)

    # The circle keys of these people for this boss (the viewer's crew: the page makes their circles open the team pop-up). Empty without a boss.
    def crew_keys(user_ids) = boss ? user_ids.map { |id| Fighters.key_for(id, boss) } : []

    # The order of the stage's ground (dashboard/_stage): you in front of the boss's feet, then your team (everybody who coded, and everybody who did not, drawn
    # at rest), then everybody else who coded. Returns [you_circle, [[crew_circle, at_rest], ...], other_circles]; the team is at most `places` people, the
    # rest of a bigger crew stand with the others. Only the page draws the resting circles: the live payload stays the people who coded.
    def stage_lineup(crew_user_ids, places: 4)
      circles = stage_fighters
      you = circles.find(&:you)
      ids = crew_user_ids.reject { |id| id == @user&.id }.first(places)
      return [ you, [], circles.reject(&:you) ] if !boss || ids.empty?

      keys = ids.to_h { |id| [ Fighters.key_for(id, boss), id ] }
      users = User.where(id: ids).index_by(&:id)
      profiles = SlackProfile.for_all(ids)
      drawn = circles.map(&:key)
      # A teammate the twelve left out because others did more is not "at rest" if they coded: they say what they coded (crew_totals), and rest only below the 15 minutes
      # that make a fighter.
      totals = crew_totals(keys.reject { |key, _| drawn.include?(key) }.values)
      crew = keys.filter_map do |key, id|
        circle = circles.find { |candidate| candidate.key == key }
        next [ circle, false ] if circle
        next unless users[id]

        seconds, shipped = totals.fetch(id, [ 0, false ])
        [ circle_for(users[id], key, seconds: seconds, shipped: shipped, profile: profiles[id]), seconds < Hours::Config.current.active_seconds ]
      end
      [ you, crew, circles.reject { |circle| circle.you || keys.key?(circle.key) } ]
    end

    def art_path = boss&.art_path

    # What a page needs to draw the boss's picture, as plain values for the live payload (JSON cannot use image_tag): the built-in picture goes
    # through the asset pipeline, a library picture is served by BossArtsController (its path carries the picture's version).
    def art_payload
      return unless boss

      path, width, height = stage_art
      url = boss.art? ? path : ActionController::Base.helpers.image_path(path)
      { url: url, width: width, height: height, alt: art_alt, cutout: path.start_with?("design/") }
    end

    # The boss's picture description: the staff-written one of a library picture, else the built-in picture's.
    def art_alt = boss&.art_alt_text

    # [path, width, height] of the picture for the card: the library picture at its own size, else the built-in cut-out.
    def stage_art
      return CUTOUT_ART unless boss&.art?

      [ art_path, *boss.art_dimensions ]
    end

    # Percent of the health that has been dealt (integer floor, 0 to 100) and the same as a fraction.
    def damage_percent = boss ? BossMath.percent(damage, boss.hp_seconds) : 0

    def damage_ratio = boss ? BossMath.ratio(damage, boss.hp_seconds) : 0.0

    # Percent of the health still standing (what the bar shows). 0 only when the boss has taken all of its health.
    def health_percent = 100 - damage_percent

    def health_ratio = 1.0 - damage_ratio

    # The words on the bar's plate: the HP left over the HP the boss started with, in plain digits, in every state ("500/500" untouched, "312/500"
    # after hits, "0/500" when it is down). The same whole numbers as hp_text, so a boss hit for less than one HP still reads "500/500" (the
    # rounding is in the boss's favour). nil when there is no boss. The bar itself (health_percent) is untouched.
    def health_text = ("#{hp_left}/#{hp_total}" if boss)

    # Health left, in HP-seconds.
    def remaining_seconds = boss.nil? ? 0 : BossMath.remaining(damage, boss.hp_seconds)

    # The boss's health in whole HP, and how much of it is left: whole HP rounded in the boss's favour (the damage is rounded down), so "0 HP
    # left" only ever means the boss is down. The price is that a boss hit for less than one HP still reads "500 of 500 HP left" (the health
    # bar's text says the same).
    def hp_total = boss ? boss.hp : 0

    def hp_left = boss ? [ boss.hp - BossMath.to_hp(damage), 0 ].max : 0

    # "312 of 500 HP left".
    def hp_text = ("#{hp_left} of #{hp_total} HP left" if boss)

    # What one shipped hour deals right now, as a display string ("10", "13.5"): the boss's base rate times the activity bonus this week earns
    # (Bosses::Multiplier). A display string, never a float, so it is exactly what staff set and the formula gave.
    def hp_per_hour = (self.class.rate_text(multiplier_milli) if boss)

    # About how many whole HP `seconds` of coding would deal if it were shipped now: the same floor-then-floor as the ship's damage (the seconds times the boss's
    # activity multiplier, then to HP), never more than the HP left. nil with no boss. An estimate (the ship pop-up says "about"): a window holding time that already hit
    # a fallen boss deals less, and a reviewer may approve fewer seconds.
    def hp_for(seconds)
      return unless boss

      [ BossMath.to_hp([ seconds.to_i, 0 ].max * multiplier_milli / 1000), hp_left ].min
    end

    # For a boss that took over within the last day: who fell and who came, in words a player who missed it can read. nil for every other boss.
    # (The page also says this live, when it happens in front of you: boss_fighters_controller.js.) Only a boss that was defeated is named as
    # having fallen: a boss that was handed over at the start of the chain ended without a defeat.
    def spawn_note
      return unless boss && boss.spawned_at && @now - boss.spawned_at < SPAWN_NOTE_FOR

      fallen = Boss.where(ended_at: boss.spawned_at).where.not(defeated_at: nil).pick(:name)
      [ ("#{fallen} was defeated." if fallen), "#{boss.name} has appeared." ].compact.join(" ")
    end

    # The sentence a screen reader (and everyone else) gets with the bar.
    def summary
      return "No boss right now." unless boss?

      "#{health_sentence}, #{hp_text}."
    end

    # The lighter segment after the real damage: what everybody's unshipped hours would deal if they were all shipped now (Bosses::Preview).
    # `{ percent:, hp:, would_defeat: }` (whole numbers and a flag, nothing about anybody), or nil when there is nothing to show or too few
    # projects make it up to hide anyone. `percent` is a floor difference, so the two segments never add up to more than the bar.
    def preview
      return unless (found = preview_result)

      { percent: found.percent, hp: BossMath.to_hp(found.hp_seconds), would_defeat: found.would_defeat }
    end

    # The same thing in words, for assistive tech: appended to the hidden summary (see `stage_summary`), never a live region of its own because
    # it changes minute to minute. No names and no counts. nil when there is no preview.
    def preview_text
      return unless (shown = preview)
      return "Everyone's unshipped hours together would be enough to defeat the boss." if shown[:would_defeat]

      share = shown[:percent].zero? ? "less than 1%" : "#{shown[:percent]}%"
      "If everyone shipped the hours they have coded so far, the boss would lose about #{shown[:hp]} more HP, #{share} of its health."
    end

    # The card's one short line (the hover/tap tip over the segment): the same fact as `preview_text`, in a few words. nil when there is no preview.
    def preview_tip
      return unless (shown = preview)
      return "Enough coded to defeat the boss, not shipped yet" if shown[:would_defeat]

      "#{shown[:hp]} HP coded, not shipped yet"
    end

    # What the visually hidden sentence beside the bar holds on load: the summary, then the preview sentence when there is one.
    def stage_summary = [ summary, preview_text ].compact.join(" ")

    # Own contribution only: the viewer's own damage to this boss, in HP-seconds (0 when they have no submitted or approved ship on it).
    # Coding that has not been shipped is not a hit.
    def contributed_seconds = @facts.user_seconds

    # Whole HP the viewer has dealt (rounded down: never more than they did).
    def contributed_hp = BossMath.to_hp(contributed_seconds)

    def contributed_text
      return unless boss?

      if contributed_seconds.positive?
        contributed_hp.positive? ? "You've dealt #{contributed_hp} HP." : "You've dealt less than 1 HP."
      else
        "Ship a project to land your first hit."
      end
    end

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

    # The viewer's own circle when Bosses::Fighters has none for them: they have not coded in the last 24 hours, OR they did but were not among the twelve
    # most active (a busy day), so it carries their own real coded time and shipping (Fighters.own_totals), never "haven't coded" for someone who has.
    # The same name, color and picture as everybody sees on their profile.
    def own_circle
      seconds, shipped = cut? ? Fighters.own_totals(@user, boss, now: @now) : [ 0, false ]
      circle_for(@user, viewer_key, you: true, seconds: seconds, shipped: shipped)
    end

    # Whether the twelve are a cut of more people (`total` counts everybody who coded): then somebody not drawn may have coded and not made the cut. Otherwise everyone
    # who coded is drawn, so somebody who is not has nothing to say, and the page asks nothing more.
    def cut? = @facts.fighters.total > @facts.fighters.circles.size

    # { user_id => [seconds, shipped] } of these people (not among the circles drawn) from their own coded time; {} when nobody was cut.
    def crew_totals(user_ids)
      boss && cut? && user_ids.any? ? Fighters.totals_for(user_ids, boss, now: @now) : {}
    end

    # The viewer's teammates who coded 15 minutes or more but were left out of the twelve, as circle payloads: what the live poll adds so the page does not put
    # them to rest with the words "has not coded". Only for the viewer's own poll (a push has nobody's team in it).
    def crew_payload(crew_user_ids)
      ids = crew_user_ids.reject { |id| id == @user&.id }
      return [] if ids.empty? || !boss

      drawn = fighters.map(&:key)
      totals = crew_totals(ids.reject { |id| drawn.include?(Fighters.key_for(id, boss)) })
      active = Hours::Config.current.active_seconds
      totals = totals.select { |_, (seconds, _)| seconds >= active }
      users = User.where(id: totals.keys).index_by(&:id)
      profiles = SlackProfile.for_all(totals.keys)
      totals.filter_map { |id, (seconds, shipped)| users[id] && circle_payload(circle_for(users[id], Fighters.key_for(id, boss), seconds: seconds, shipped: shipped, profile: profiles[id])) }
    end

    # A circle for somebody who is not among the drawn (a teammate who has not coded, or you): their name, color and picture. Without `seconds` no coded time, no hit.
    def circle_for(user, key, you: false, seconds: 0, shipped: false, profile: SlackProfile.for(user))
      row = profile
      slug = user.public_slug
      Fighters::Circle.new(key: key, name: user.public_name(row), slug: slug, tone: Profiles::Presenter.tone_for(slug), you: you,
                           size: seconds.zero? ? 1 : Fighters.size_for(seconds), tier: seconds.zero? && !shipped ? :idle : Fighters.tier_for(seconds, shipped), minutes: seconds / 60,
                           avatar: row&.picture_version, slack_id: user.slack_id.presence)
    end

    # How many people coded at least 15 minutes in the last 24 hours, and how many of them shipped to this boss in that time. Counts of
    # everybody, not only of the circles drawn.
    def fighter_count = @facts.fighters.total

    def shipper_count = @facts.fighters.shippers

    # Nobody coded in the last day: the stage has no circles (and no visible text; the arena sentence says so for screen readers).
    def quiet? = fighter_count.zero?

    def community_text
      return (boss? ? "Nobody has coded in the last day. Be the first to hit it." : "Nobody has coded in the last day.") if quiet?

      coded = fighter_count == 1 ? "1 person coded in the last day." : "#{fighter_count} people coded in the last day."
      shipper_count.positive? ? "#{coded} #{shipper_count} of them shipped." : coded
    end

    # The visually hidden sentence in the arena: everything the circles mean, in words, "Nobody has coded in the last day"
    # included when the arena is empty (nothing about it is drawn on the stage).
    def arena_text = [ community_text, contributed_text ].compact_blank.join(" ")

    # Everything the live stage redraws from (GET /boss/fighters, boss_fighters_controller.js), as plain values: the public payload plus the
    # parts that are the viewer's own. Only the public bits of a circle: no id, no email, no real name, no exact minutes. `damage_text` is the
    # viewer's own total and `own_key` the key of their own circle.
    def live_payload(crew_user_ids: [])
      public_payload.merge(damage_text: contributed_text, own_key: own_key, arena_text: arena_text, crew: crew_payload(crew_user_ids))
    end

    # What is pushed to EVERY open dashboard (Bosses::Live, BossStageChannel): the stage without anything about the viewer. Build it with
    # `user: nil`, so no circle is marked `you` and nobody's own total is read. The viewer's own sentence (`damage_text`) is not in it; the page
    # keeps its own and puts it back into the arena sentence from `community_text`, which is the part that is the same for everyone. `boss_id`
    # says which boss it is about (a page that shows another one swaps to this one, picture included: that is how a spawn reaches every open
    # page). Every key is stable, so a page opened before a deploy simply ignores the ones it does not know.
    def public_payload
      { state: state, boss_id: boss_id, boss_name: boss_name, art: art_payload, health_percent: health_percent, damage_percent: damage_percent,
        health_text: health_text, hp_total: hp_total, hp_left: hp_left, hp_per_hour: hp_per_hour, hp_text: hp_text, summary: summary,
        community_text: community_text, total: fighter_count, shippers: shipper_count, fighters: fighters.map { |circle| circle_payload(circle) },
        preview: preview, preview_text: preview_text, preview_tip: preview_tip }
    end

    private

    def boss = @facts.boss

    def damage = @facts.damage

    # The viewer's own circle key for this boss (nil without a viewer).
    def viewer_key = (Fighters.key_for(@user.id, boss) if @user)

    def multiplier_milli = @multiplier_milli ||= Multiplier.for(boss, at: @now)

    # Looked up once per presenter. Given the damage and the multiplier it already has, so the preview adds no query of its own beyond the
    # shared, cached aggregate.
    def preview_result
      return unless boss
      return @preview_result if defined?(@preview_result)

      @preview_result = Preview.call(boss, now: @now, damage: damage, multiplier_milli: multiplier_milli)
    end

    def circle_payload(circle)
      { key: circle.key, name: circle.name, title: circle.title, initial: circle.initial, tone: circle.tone, size: circle.size, tier: circle.tier.to_s, path: circle.path, avatar_url: circle.avatar_url,
        you: circle.you, label: circle.label, detail: circle.detail, status: circle.status, hint: circle.hint, motion: circle.motion }
    end

    def health_sentence
      if !damage.positive? then "Boss at full health, no hits yet"
      elsif damage_percent.zero? then "Boss has taken under 1% damage"
      else "Boss at #{health_percent}% health"
      end
    end

    def gather(user, now)
      boss = Current.live
      return Facts.new(boss: nil, damage: 0, user_seconds: 0, fighters: Fighters.call(nil, now: now)) unless boss

      Facts.new(boss: boss, damage: Damage.for(boss), user_seconds: (user ? Damage.for_user(boss, user) : 0), fighters: Fighters.call(boss, now: now))
    end
  end
end
