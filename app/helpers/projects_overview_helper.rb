# Wording and small choices for the projects overview versions (app/views/projects/overviews). Pure formatting over a
# Projects::Overview::Row: nothing here queries.
module ProjectsOverviewHelper
  # Steps that are urgent enough to show on a project that is not the active one (a sent-back ship, a draft left open).
  URGENT_STEPS = %i[fix_ship continue_draft].freeze

  # The one fact about a project, chosen in this order: a ship state that matters, else nothing linked, else the time not in a ship yet.
  # Nil when there is nothing to say (and for a project a rejection closed: its state says it).
  def overview_fact(row)
    return if row.closed? || row.archived?

    if row.next_step&.kind == :fix_ship then "Changes needed"
    elsif row.ships.any?(&:status_submitted?) then "Waiting for review"
    elsif row.hackatime_names.empty? then "No Hackatime project yet"
    elsif row.unshipped_seconds >= 60 then "#{Dashboard::Duration.compact(row.unshipped_seconds, pad: true)} not shipped yet"
    end
  end

  # The row's next step as a link. Only the active project's step is primary (one filled button per view); others are quiet.
  # A step that goes to the project's page carries the same data every such link carries (project_edit_link_data).
  def overview_step_link(row, class_name:)
    step = row.next_step
    return unless step

    data = step.path == edit_project_path(row.project) ? project_edit_link_data : {}
    link_to step.label, step.path, class: class_name, data: data
  end

  # Whether any of these rows has a picture: only then does their list reserve the trailing picture column (.ov-list--pics), so a list with none is exactly as before.
  def overview_pictures?(rows) = rows.any?(&:picture)

  def overview_list_class(rows) = class_names("card", "ov-list", "ov-list--pics": overview_pictures?(rows))

  def overview_urgent_step?(row) = URGENT_STEPS.include?(row.next_step&.kind)

  # A project's page, by name: the link every version uses for a project's name. It ends in a small chevron that says it goes somewhere. The last few
  # characters of the name and the chevron sit in one no-wrap piece, so the chevron never lands on a line of its own.
  def overview_name_link(row, **options)
    name = row.display_name
    tail = name[/\S+\z/].to_s.last(12)
    head = name.delete_suffix(tail)
    chevron = tag.span(icon(:"chevron-down", size: 16), class: "ov-name__go", data: { icon_box: true })
    label = safe_join([ head, tag.span(safe_join([ tail, chevron ]), class: "ov-name__end") ])
    link_to label, edit_project_path(row.project), class: class_names("ov-name", options.delete(:class)), data: project_edit_link_data.merge(options.delete(:data) || {}), **options
  end

  # The lead line only means something once there is a choice: two or more live projects.
  def overview_choice?(overview) = overview.live_rows.size > 1

  def overview_ships_label(count) = pluralize(count, "ship")
end
