module AdminMcp::Tools::Projects
  # The staff projects list (/admin/projects), with each project's counted time (Projects::CodedTime).
  class FindProjects < AdminMcp::Tool
    reads "find_projects", "Find projects",
          "Projects as the staff list shows them: name, kind, owner (display name and user id), active or archived, the staff review status (unreviewed, " \
          "ok, flagged), counted coded hours and links. q matches the start of a word in the name. Newest first. Answers { total, projects }.",
          { q: { type: "string", maxLength: 100, description: "Words of the project name." },
            user_id: { type: "integer", description: "Only this person's projects." },
            review_status: { type: "string", enum: Project::REVIEW_STATUSES },
            **AdminMcp::Tool::PAGE }

    def self.run(args, _caller)
      projects = Project.all
      projects = projects.where(user_id: args[:user_id]) if args[:user_id]
      projects = projects.where(review_status: args[:review_status]) if args[:review_status].presence_in(Project::REVIEW_STATUSES)
      words = text(args[:q]).split.first(5)
      words.each { |word| projects = projects.where("projects.name ILIKE ? OR projects.name ILIKE ?", "#{Project.sanitize_sql_like(word)}%", "% #{Project.sanitize_sql_like(word)}%") }
      total, rows = page(projects.order(created_at: :desc, id: :desc), args)
      rows = rows.joins(Projects::CodedTime.join_sql).select("projects.*, COALESCE(coded.coded_seconds, 0) AS coded_seconds").includes(:user)
      { total: total, projects: rows.map { AdminMcp::Present.project(it, coded_seconds: it.coded_seconds) } }
    end
  end

  # One project's admin page.
  class GetProject < AdminMcp::Tool
    reads "get_project", "Get one project",
          "A project as its admin page shows it: what the player wrote (the idea), kind, links, the tutorial answer, the Hackatime projects linked, counted " \
          "hours by week, the staff review history with notes, and its ships (get_ship opens one).",
          { project_id: { type: "integer", description: "The project id." } }, required: %w[project_id]

    def self.run(args, _caller)
      project = Project.includes(:user).find(args[:project_id])
      by_date = Projects::CodedTime.seconds_by_date(project)
      AdminMcp::Present.project(project, coded_seconds: by_date.values.sum).merge(
        idea: project.idea, based_on_tutorial: project.based_on_tutorial, tutorial_url: project.tutorial_url, todos: project.todos,
        hackatime_projects: project.hackatime_links.order(:id).pluck(:hackatime_project),
        hours_by_week: Projects::CodedTime.by_week(by_date).to_h { |week, seconds| [ week, AdminMcp::Present.hours(seconds) ] },
        reviews: ProjectReview.where(project_id: project.id).includes(:reviewer).order(created_at: :desc).limit(20)
                              .map { { at: it.created_at, status: it.status, by: AdminMcp::Present.staff(it.reviewer), note: it.note } },
        ships: AdminMcp::Tools::Ships.visible.where(project_id: project.id).order(submitted_at: :desc).map { { id: it.id, status: it.status, submitted_at: it.submitted_at, coded_hours: AdminMcp::Present.hours(it.coded_seconds) } }
      )
    end
  end
end
