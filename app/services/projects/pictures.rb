module Projects
  # The picture a project shows in the lists and page headers: one a player already submitted, never uploaded for this. One rule, one place:
  #
  #   1. the first screenshot (lowest position) of the project's newest ship that has one the player themself added. Rejected and withdrawn ships are
  #      skipped (their pictures are not what the project is now); a draft counts (it is the player's own newest work). Staff additions are never used
  #      (the player cannot see them, so ShipImagesController would answer 404). Only while the screenshot flag is on: the route does not exist without it.
  #   2. else the screenshot of the ship the project was imported from (Crescent, Terra), when it has one.
  #   3. else nothing: a project with no picture shows no tile at all.
  #
  # `Projects::Pictures.for(projects)` answers a { project_id => Picture } for the whole list in at most two queries (the ships, unless the caller hands
  # them in, and one `pluck` of positions), and loads no picture bytes: the page's <img> asks the existing owner-only routes (ShipImagesController,
  # YswsImportsController#screenshot) for them. A ship screenshot is asked for as `?size=thumb`, the small rendition (about 256px, a few KB); an imported one is
  # already Airtable's 512px thumbnail (tens of KB), so it is used as it is. `projects` must be one player's own (the routes check the owner again).
  module Pictures
    Picture = Data.define(:path)

    SKIPPED_STATUSES = %w[rejected withdrawn].freeze

    module_function

    # `ships_by_project` may be given, { project_id => [ships newest first] }, when the caller already loaded them (Projects::Overview): then they cost nothing.
    def for(projects, ships_by_project: nil)
      projects = Array(projects)
      return {} if projects.empty?

      chosen = {}
      if Features.enabled?(:ship_screenshots)
        ships_by_project ||= Ship.where(project_id: projects.map(&:id)).where.not(status: SKIPPED_STATUSES).newest_first.select(:id, :project_id, :status).group_by(&:project_id)
        first_position = ShipImage.where(ship_id: ships_by_project.values.flatten.map(&:id), staff_added: false).group(:ship_id).minimum(:position)
        projects.each do |project|
          ship = ships_by_project.fetch(project.id, []).find { |candidate| first_position.key?(candidate.id) && SKIPPED_STATUSES.exclude?(candidate.status) }
          chosen[project.id] = Picture.new(path: routes.ship_image_path(ship.id, first_position.fetch(ship.id), size: "thumb")) if ship
        end
      end

      projects.each do |project|
        next if chosen.key?(project.id)

        imported = project.imported_ship
        chosen[project.id] = Picture.new(path: routes.public_send("#{imported.ysws}_screenshot_path", imported.id)) if imported&.screenshot?
      end
      chosen
    end

    def routes = Rails.application.routes.url_helpers
  end
end
