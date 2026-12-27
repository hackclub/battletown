module Ships
  # What the staff review page reads about one ship besides the ship itself, gathered in one place so the page (Admin::ShipsController) and the admin
  # MCP server's get_ship read the same things: the project's ships, the quests the player attached, the earlier ship's screenshots, the answers that
  # carry over from an earlier ship, and the checklist built from them. Drafts are the teen's own and are never part of it.
  class ReviewContext
    attr_reader :ship

    def initialize(ship)
      @ship = ship
    end

    def self.visible = Ship.where.not(status: "draft")

    # [[hackatime project, seconds]] for the projects a ship counted, inside its window. A linked project with no time shows 0.
    def self.hackatime_hours(ship)
      names = ship.hackatime_projects.presence || ship.project.hackatime_links.pluck(:hackatime_project)
      return [] if names.empty?

      # A name another program already counted (flag `double_claim_floor`) is read from its own first counted date, so this agrees with the recomputed ship.
      floors = ship.status_submitted? || ship.status_changes_needed? ? HackatimeNameFloor.counts_from(ship.user_id, names) : {}
      names.map do |name|
        from = [ ship.window_start_date, floors[name] ].compact.max
        [ name, HourEntry.where(user_id: ship.user_id, hackatime_project: name, local_date: from..ship.window_end_date).sum(:seconds).to_i ]
      end
    end

    def quests? = @quests ||= Features.enabled?(:quests, ship.user)

    def screenshots? = Features.enabled?(:ship_screenshots)

    # The project's ships, newest first (a ship's number is its place counted from the oldest).
    def history
      @history ||= self.class.visible.where(project_id: ship.project_id)
                       .then { |scope| quests? ? scope.includes(ship_quests: :quest) : scope }
                       .then { |scope| screenshots? ? scope.includes(:staff_images) : scope }
                       .order(submitted_at: :desc, id: :desc).to_a
    end

    # This ship's number on its project (1 for the first), or nil.
    def ship_number
      at = history.index { |entry| entry.id == ship.id }
      at && history.size - at
    end

    def attached_quests = @attached_quests ||= quests? ? ship.ship_quests.includes(:quest).order(:id).to_a : []

    # Quests this player already had confirmed on another ship: they never pay twice, so they get no check.
    def already_counted = @already_counted ||= quests? ? ShipQuest.confirmed.where(user_id: ship.user_id).where.not(ship_id: ship.id).pluck(:quest_id) : []

    # The newest earlier ship of this project that has screenshots, and whether this ship's PRIMARY picture is byte-for-byte that ship's primary (same
    # sha256 of the stored WebP). The primary is the first of the staff view (`staff_images`: staff_position, falling back to position, and staff-removed
    # pictures left out), the same one the review page and the Unified snapshot lead with. Only the primary is compared: a reviewer who fixes a stale
    # screenshot adds their own picture of the new work as the primary, and the player's old one stays behind it, so any-picture-matches would still say
    # "same". `images` is the earlier ship's whole staff view, primary first. Nil when there is no earlier ship with pictures, or this ship has none. Only
    # for the "is this a new screenshot?" check.
    def screenshot_compare
      return @screenshot_compare if defined?(@screenshot_compare)

      @screenshot_compare = nil
      return unless screenshots?

      mine = ship.staff_images.first
      return unless mine

      earlier = self.class.visible.where(project_id: ship.project_id).where.not(id: ship.id).where("ships.submitted_at < ?", ship.submitted_at || Time.current)
                    .order(submitted_at: :desc, id: :desc).detect { |other| other.staff_images.exists? }
      return unless earlier

      theirs = earlier.staff_images.to_a
      @screenshot_compare = { ship: earlier, images: theirs, same: mine.sha256 == theirs.first.sha256 }
    end

    # Yes answers from an earlier ship whose input has not changed (Ships::ReviewCarry), or nil.
    def carry = @carry ||= ReviewCarry.for(ship, history)

    def checklist = @checklist ||= Checklist.call(ship, self)
  end
end
