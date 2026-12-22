require "net/http"
require "json"

module Ships
  # Leaves out the time a project already shipped to another program BEFORE anything is shown (flag `trim_shipped_elsewhere`, which needs `double_claim_floor`).
  #
  # The cutoffs themselves are the ones Ships::DoubleClaimFloor stores after a submit (HackatimeNameFloor), and Ships::Window, the dashboard, the ship form, the coins and
  # Ships::Submit already read them, so once a row exists every number agrees with every other. This service only writes the rows EARLY, from a project instead of a ship:
  #
  #   Ships::ShippedElsewhere.refresh(project)       # asks the Unified YSWS DB (and Cupid) and stores what it finds. Network: only ever from a job (TrimShippedElsewhereJob).
  #   Ships::ShippedElsewhere.request(project)       # a link, a URL or a page asked for it: queues the job, at most one a minute per project. Never touches the network.
  #   Ships::ShippedElsewhere.ensure_fresh(project)  # the same, unless the last answer is still fresh. What a page render calls.
  #   Ships::ShippedElsewhere.programs(project, window)  # [program names] the trim took time from (read from the rows only), [] when nothing was removed.
  #
  # WHAT TRIMS, per record of another program that could include the window's time (UnifiedYsws::DoubleClaim `possible`):
  #   - the same code URL or playable link and an approval date (not in the future): a floor, the name counts from the day after (HackatimeNameFloor, as after a submit).
  #   - the same person naming the Hackatime project with a date range (Terra: "name 10/12/2026-10/18/2026"): a RANGE, only those days of that name are left out (HackatimeNameRange).
  #   - the same person naming the project with no range at all, and an approval date: a floor for that name (the fallback, as for a link).
  #   - a Cupid game (the playable or repository link) with approved ships: a floor at the latest day Cupid approved one (`cupid_reviewed`).
  # Not trimmed, as before: a record with no approval date (the reviewer's blocker), a game listed on Cupid and not approved (the pre-ship block stands).
  #
  # A project with a ship waiting for review is left alone, so a waiting ship's numbers never move because of a page (Ships::DoubleClaimFloor still does its own work for it).
  # Rows are never removed here and a row staff lifted is never written again. Unified down: nothing changes, and the next request tries again.
  module ShippedElsewhere
    FRESH_FOR = 30.minutes
    UNCHECKED_FOR = 1.minute
    CUPID_GAME = %r{\Ahttps://cupid\.hackclub\.com/play/(?<id>[a-z0-9]+)}i

    Outcome = Data.define(:status, :floors, :ranges)

    class << self
      # Tests and local previews only: callables that stand in for the network (-> ship { Verdict } and -> game_id { [{ "status", "reviewedAt" }] }). Nil in production.
      attr_accessor :double_claim, :cupid_ships
    end

    module_function

    def enabled?(user = nil)
      Features.enabled?(:trim_shipped_elsewhere, user) && HackatimeNameFloor.enabled? && HackatimeNameFloor.table_ready? && HackatimeNameRange.table_ready?
    end

    def request(project)
      return unless enabled?(project.user)
      return unless Rails.cache.write("trim_elsewhere/queued/#{project.id}", true, unless_exist: true, expires_in: 1.minute)

      TrimShippedElsewhereJob.perform_later(project.id)
    rescue StandardError => error
      Rails.logger.warn("[Ships::ShippedElsewhere] not queued (#{error.class})")
    end

    def ensure_fresh(project)
      return unless enabled?(project.user)
      return if Rails.cache.exist?(fresh_key(project))

      request(project)
    rescue StandardError => error
      Rails.logger.warn("[Ships::ShippedElsewhere] freshness check failed (#{error.class})")
    end

    def fresh_key(project) = "trim_elsewhere/fresh/#{project.id}/#{Digest::SHA256.hexdigest(inputs(project).to_json).first(16)}"

    def inputs(project) = [ project.repo_url.to_s, project.demo_url.to_s, project.hackatime_links.order(:hackatime_project).pluck(:hackatime_project) ]

    # Asks and stores. Never raises.
    def refresh(project)
      return Outcome.new(:off, 0, 0) unless enabled?(project.user)

      names = project.hackatime_links.real.order(:hackatime_project).pluck(:hackatime_project)
      return Outcome.new(:no_names, 0, 0) if names.empty?
      return Outcome.new(:waiting, 0, 0) if project.ships.where(status: "submitted").exists?

      window = Window.call(project, floors: {}, ranges: {}) # the time as it stands before any cutoff: the claims are dated against its first day
      if window.empty? || window.start_date.nil?
        Rails.cache.write(fresh_key(project), true, expires_in: FRESH_FOR)
        return Outcome.new(:nothing_coded, 0, 0)
      end

      ship = Ship.new(user_id: project.user_id, project_id: project.id, repo_url: project.repo_url.to_s.strip, demo_url: project.demo_url.to_s.strip, coded_seconds: window.seconds,
                      window_start_date: window.start_date, window_end_date: window.end_date, daily_seconds: window.seconds_by_date.transform_keys(&:to_s), hackatime_projects: names)
      verdict = double_claim ? double_claim.call(ship) : UnifiedYsws::DoubleClaim.check(ship, force: true)
      floors = ranges = 0
      cupid = cupid_floor(ship)
      if verdict.unchecked? && cupid.nil?
        Rails.cache.write(fresh_key(project), true, expires_in: UNCHECKED_FOR)
        return Outcome.new(:unchecked, 0, 0)
      end

      project.user.transaction do
        project.user.lock!
        next if project.ships.where(status: "submitted").exists? # a ship was sent while we asked: leave its numbers alone

        found = verdict.unchecked? ? [] : verdict.possible
        lifted = HackatimeNameFloor.where(user_id: project.user_id).where.not(lifted_at: nil).pluck(:source_record_id)
        floors += store_link_floors(project, names, found, lifted)
        name_floors, name_ranges = store_name_floors_and_ranges(project, names, found, lifted)
        floors += name_floors
        ranges += name_ranges
        floors += store_cupid_floor(project, names, cupid, lifted) if cupid
      end
      Rails.cache.write(fresh_key(project), true, expires_in: verdict.unchecked? ? UNCHECKED_FOR : FRESH_FOR)
      Outcome.new(verdict.unchecked? ? :unchecked : :checked, floors, ranges)
    rescue StandardError => error
      Rails.logger.warn("[Ships::ShippedElsewhere] #{error.class}")
      Outcome.new(:error, 0, 0)
    end

    # The programs whose time the stored cutoffs took out of `window` (the project's current window), or [] when nothing was removed. Reads the database only.
    def programs(project, window)
      return [] unless enabled?(project.user) && window && !window.hackatime_projects.empty?

      bare = Window.call(project, floors: {}, ranges: {})
      return [] unless bare.seconds > window.seconds

      names = window.hackatime_projects
      found = HackatimeNameFloor.standing.where(user_id: project.user_id, hackatime_project: names).pluck(:program) +
              HackatimeNameRange.standing.where(user_id: project.user_id, hackatime_project: names).pluck(:program)
      found.flat_map { |program| program.to_s.split(",") }.map(&:strip).reject(&:blank?).uniq
    rescue StandardError
      []
    end

    def store_link_floors(project, names, claims, lifted)
      cutoffs = claims.filter_map do |claim|
        next if (claim.kinds & DoubleClaimFloor::STRONG_TIES).empty? || lifted.include?(claim.record_id)

        date = DoubleClaimFloor.cutoff_date(claim)
        [ claim, date ] if date
      end
      DoubleClaimFloor.store_floors(project.user_id, cutoffs, names)
    end

    # A record that only names the project: its dated ranges leave those days out; with no range and an approval date, the name counts from the day after it.
    def store_name_floors_and_ranges(project, names, claims, lifted)
      floors = ranges = 0
      claims.each do |claim|
        next unless claim.kinds.include?("person_project") && !lifted.include?(claim.record_id)

        by_name = Array(claim.ranges).group_by(&:first)
        by_name.each do |name, rows|
          next unless names.include?(name)

          rows.each do |(_, from, to)|
            row = HackatimeNameRange.find_or_initialize_by(user_id: project.user_id, hackatime_project: name, source_record_id: claim.record_id, from_date: Date.iso8601(from))
            next if row.persisted? || row.lifted_at

            row.assign_attributes(to_date: Date.iso8601(to), program: claim.program.to_s.first(200), other_hours: claim.hours)
            ranges += 1 if row.save
          end
        end
        date = DoubleClaimFloor.cutoff_date(claim)
        next unless date && (claim.kinds & DoubleClaimFloor::STRONG_TIES).empty?

        loose = Array(claim.unranged).select { |name| names.include?(name) }
        # A name alone is a weak match (project 135, 2026-12-22: a 1.5 h record naming a Hackatime project called "Projects" took 13.55 h off a project). So the floor is
        # only written when the other program counted at least as many hours as it would remove from this project; a standing row that no longer passes is lifted.
        # The reviewer-side double_claim blocker still flags a record skipped here.
        allowed = loose.select { |name| name_floor_allowed?(project, names, name, claim, date) }
        floors += DoubleClaimFloor.store_floors(project.user_id, [ [ claim, date ] ], allowed) if allowed.any?
      end
      [ floors, ranges ]
    end

    LIFT_REASON = "Other program counted fewer hours than this would remove".freeze

    # True when the name-only floor for `claim` may stand: the record's hours cover the hours it removes from the project's current window. A floor row that stands
    # already and fails is lifted here (never deleted) and reads as not allowed.
    def name_floor_allowed?(project, names, name, claim, date)
      row = HackatimeNameFloor.find_by(user_id: project.user_id, hackatime_project: name, source_record_id: claim.record_id)
      return false if row&.lifted_at

      removed = name_floor_removes_hours(project, names, name, row ? row.cutoff_date : date, claim.record_id)
      return true if claim.hours.to_f >= removed

      row&.update!(lifted_at: Time.current, lifted_reason: LIFT_REASON)
      false
    end

    # Hours of the project's window (as it stands, with every other standing cutoff) that a floor from `date` on `name` would take away.
    def name_floor_removes_hours(project, names, name, date, record_id)
      standing = HackatimeNameFloor.standing.where(user_id: project.user_id, hackatime_project: names).where.not(source_record_id: record_id)
      floors = standing.group(:hackatime_project).maximum(:cutoff_date).transform_values { |day| day + HackatimeNameFloor::DAYS_AFTER_CUTOFF }
      ranges = HackatimeNameRange.ranges_for(project.user_id, names)
      without = Window.call(project, floors: floors, ranges: ranges).seconds
      candidate = date + HackatimeNameFloor::DAYS_AFTER_CUTOFF
      with = Window.call(project, floors: floors.merge(name => [ floors[name], candidate ].compact.max), ranges: ranges).seconds
      (without - with) / 3600.0
    end

    # Cupid's public page for the game lists the ships it approved, each with the time it was reviewed (milliseconds).
    def cupid_floor(ship)
      id = [ ship.repo_url, ship.demo_url ].filter_map { |link| CUPID_GAME.match(link.to_s.strip)&.[](:id) }.first
      return unless id

      list = cupid_ships ? cupid_ships.call(id) : fetch_cupid_ships(id)
      days = Array(list).select { |entry| entry["status"] == "approved" && entry["reviewedAt"] }.map { |entry| Time.zone.at(entry["reviewedAt"].to_i / 1000).to_date }
      days.max && { id: id, date: days.max, hours: Array(list).sum { |entry| entry["approvedHours"].to_f } }
    rescue StandardError
      nil
    end

    def fetch_cupid_ships(id)
      uri = URI("https://cupid.hackclub.com/api/games/#{ERB::Util.url_encode(id)}/ships")
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 3, read_timeout: 5) { |http| http.request(Net::HTTP::Get.new(uri)) }
      response.code == "200" ? JSON.parse(response.body)["ships"] : nil
    end

    def store_cupid_floor(project, names, cupid, lifted)
      record_id = "cupid:#{cupid[:id]}".first(40)
      return 0 if lifted.include?(record_id)

      names.count do |name|
        row = HackatimeNameFloor.find_or_initialize_by(user_id: project.user_id, hackatime_project: name, source_record_id: record_id)
        next false if row.persisted?

        row.assign_attributes(program: "Cupid", other_hours: cupid[:hours], cutoff_date: cupid[:date], cutoff_source: "cupid_reviewed")
        row.save
      end
    end
    private_class_method :store_link_floors, :store_name_floors_and_ranges, :name_floor_allowed?, :name_floor_removes_hours, :cupid_floor, :fetch_cupid_ships, :store_cupid_floor
  end
end
