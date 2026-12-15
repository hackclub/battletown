module Projects
  # Everything the projects overview page draws, worked out once, so no version of the page computes anything in its view.
  #
  #   overview = Projects::Overview.for(user)
  #   overview.live_rows        # open projects (active one first, then the oldest first), each a Projects::Overview::Row
  #   overview.rows_by_age      the same open projects, oldest first, the active one not moved
  #   overview.archived_rows    # archived projects, oldest first
  #   overview.active_row       # the row of the active project, or nil
  #   overview.can_add?         # under the project limit (Project::MAX_PER_USER)
  #   overview.any_approved_ship?
  #   overview.rows             # live_rows + archived_rows
  #
  # A Row is immutable. Its fields:
  #   project            the Project (hackatime_links and imported_ship are loaded)
  #   state              :active, :live, :closed (a rejected ship closed it to new ships) or :archived
  #   display_name       Project#display_name
  #   kind               { emoji:, name:, ... } from OnboardingsHelper::PROJECT_KINDS
  #   hackatime_names    names of the linked Hackatime projects, in link order
  #   unshipped_seconds  coded time not in a ship yet (Ships::Window); 0 for an archived project or one with no Hackatime project
  #   ships              the project's ships, newest first, already loaded (only the columns a card needs), ready for projects/_ship_history
  #   latest_ship        ships.first or nil
  #   ship_count         ships.size
  #   picture            Projects::Pictures::Picture (its `path`) or nil: a screenshot the player already submitted (see Projects::Pictures). No bytes, no extra query per project.
  #   next_step          one Step(kind:, label:, path:) or nil. Chosen in this order: fix a ship sent back (:fix_ship), continue a draft
  #                      (:continue_draft), link a Hackatime project (:link_hackatime), add a git link (:add_git_link), ship (:ship, there is
  #                      unshipped time), view the ship waiting for review (:view_ship). Nil for an archived or closed project.
  #
  # Queries: one for the projects (with links and imported ships preloaded: three more), one for all the ships, and for each open project
  # with a linked Hackatime project the three that Ships::Window makes, plus two for the pictures (the ship ids' images and the flag's lookup). A page of n such projects costs 7 + 3n.
  class Overview
    Step = Data.define(:kind, :label, :path)
    Row = Data.define(:project, :state, :display_name, :kind, :hackatime_names, :unshipped_seconds, :ships, :next_step, :picture) do
      def latest_ship = ships.first
      def ship_count = ships.size
      def active? = state == :active
      def archived? = state == :archived
      def closed? = state == :closed
    end

    SHIP_COLUMNS = %i[id project_id status coded_seconds approved_seconds rejection_reason review_todos reviewed_at boss_counted submitted_at created_at].freeze

    def self.for(user) = new(user)

    include Rails.application.routes.url_helpers

    def initialize(user)
      @user = user
    end

    def rows = live_rows + archived_rows
    def active_row = live_rows.find(&:active?)
    def can_add? = projects.size < Project::MAX_PER_USER
    def any_approved_ship? = rows.any? { |row| row.ships.any?(&:status_approved?) }

    def live_rows
      @live_rows ||= projects.select(&:status_active?).sort_by { |project| [ project.active? ? 0 : 1, project.created_at, project.id ] }.map { |project| row_for(project) }.freeze
    end

    # The open projects in the order they were made, oldest first, whichever is active: for a list that must not move when the choice changes.
    def rows_by_age
      @rows_by_age ||= live_rows.sort_by { |row| [ row.project.created_at, row.project.id ] }.freeze
    end

    def archived_rows
      @archived_rows ||= projects.select(&:status_archived?).sort_by { |project| [ project.created_at, project.id ] }.map { |project| row_for(project) }.freeze
    end

    private

    def projects
      @projects ||= @user.projects.includes(:hackatime_links, :imported_ship).to_a
    end

    # The ships here carry only SHIP_COLUMNS, which is all Pictures reads (id, project_id, status).
    def pictures
      @pictures ||= Pictures.for(projects, ships_by_project: ships_by_project)
    end

    def ships_by_project
      @ships_by_project ||= @user.ships.where(project_id: projects.map(&:id)).newest_first.select(*SHIP_COLUMNS).group_by(&:project_id)
    end

    def row_for(project)
      ships = ships_by_project.fetch(project.id, []).freeze
      names = project.hackatime_links.sort_by(&:id).map(&:hackatime_project).freeze
      rejected = Project.decision_ship(ships, "rejected")
      state = if project.status_archived? then :archived elsif rejected then :closed elsif project.active? then :active else :live end
      unshipped = state == :archived || names.empty? ? 0 : Ships::Window.call(project).seconds
      Row.new(project: project, state: state, display_name: project.display_name, kind: OnboardingsHelper::PROJECT_KINDS.fetch(project.kind, OnboardingsHelper::PROJECT_KINDS.fetch("undecided")),
              hackatime_names: names, unshipped_seconds: unshipped, ships: ships, next_step: next_step(project, state, ships, names, unshipped), picture: pictures[project.id])
    end

    def next_step(project, state, ships, names, unshipped)
      return if state == :archived || state == :closed

      if (fix = Project.decision_ship(ships, "changes_needed"))
        Step.new(kind: :fix_ship, label: "Fix and ship again", path: new_project_ship_path(project, from: fix.id))
      elsif (draft = ships.find(&:status_draft?))
        Step.new(kind: :continue_draft, label: "Continue the draft", path: edit_ship_path(draft))
      elsif names.empty?
        Step.new(kind: :link_hackatime, label: "Link a Hackatime project", path: edit_project_path(project))
      elsif project.repo_url.blank?
        Step.new(kind: :add_git_link, label: "Add a git link", path: edit_project_path(project))
      elsif unshipped.positive?
        Step.new(kind: :ship, label: "Ship", path: new_project_ship_path(project))
      elsif (waiting = ships.find(&:status_submitted?))
        Step.new(kind: :view_ship, label: "View the ship", path: ship_path(waiting))
      end
    end
  end
end
