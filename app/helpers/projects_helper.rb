module ProjectsHelper
  FIELD_LABELS = { name: "Name", kind: "Type", idea: "Idea", repo_url: "Git link", demo_url: "Demo link", tutorial_url: "Tutorial link", base: "" }.freeze

  # The `data:` for any link to a project's edit page. Contract: every link to edit_project_path anywhere in the app passes
  # `data: project_edit_link_data`; it returns `{ turbo_frame: "new_project" }` when the edit page opens as a pop-up (version c), and `{}` otherwise.
  # A page with such a link renders projects/_modal.
  def project_edit_link_data = project_variant(:edit) == "c" ? { turbo_frame: "new_project" } : {}

  def project_kind_info(kind) = OnboardingsHelper::PROJECT_KINDS.fetch(kind, OnboardingsHelper::PROJECT_KINDS.fetch("undecided"))

  def project_kind_options = OnboardingsHelper::PROJECT_KINDS.map { |kind, info| [ "#{info[:emoji]} #{info[:name]}", kind ] }

  # An outbound link to a project's git or demo URL. They are validated as https when saved; this checks
  # again at render time so nothing but an https URL can ever become an href.
  def project_external_link(label, url)
    return unless url.to_s.start_with?("https://")

    link_to label, url.to_s, rel: "noopener noreferrer", target: "_blank"
  end

  # A plain external link to Hack Club Jams (guides and tutorials), the one place the app points people who need an idea or a guide. Opens in a new tab.
  # The address is Jams::URL; there are no guide pages of our own.
  def jams_link(text = Jams::NAME, **options)
    link_to text, Jams::URL, **options, target: "_blank", rel: "noopener noreferrer"
  end

  # "Name is too long ..." style sentences with the labels people see on the form.
  def project_error_messages(record) = project_error_entries(record).map(&:first)

  # The same sentences with the field each is about: [["Name can't be blank", :name], ...]. The error box marks each line with its field, so
  # the add-a-project form can drop a line as soon as that field is fixed (stale_errors_controller.js).
  def project_error_entries(record)
    record.errors.map do |error|
      label = FIELD_LABELS.fetch(error.attribute, error.attribute.to_s.humanize)
      [ label.empty? ? error.message : "#{label} #{error.message}", error.attribute ]
    end
  end

  # The "Make it active" button inside the banner that follows adding a project while another one is active (flash[:activate_project]
  # holds the new project's id). A PATCH to the same route as the card's Make active; the name rides along for screen readers only.
  def flash_make_active_button
    project = current_user && flash[:activate_project].presence && current_user.projects.live.find_by(id: flash[:activate_project])
    return unless project && !project.active?

    button_to activate_project_path(project), method: :patch, class: "btn btn--sm", form_class: "flash__action" do
      safe_join([ "Make it active", tag.span(" (#{project.display_name})", class: "visually-hidden") ])
    end
  end

  # The heading of an error box: singular for one problem, plural for several.
  def fix_heading(count) = count == 1 ? "One thing to fix" : "A few things to fix"

  # The card's view of Project#rejected_ship and the ship that still needs its fix, from the ships the card already loaded (newest first): no query per card.
  def project_rejected_ship(ships) = Project.decision_ship(ships, "rejected")

  def project_fix_ship(ships) = Project.decision_ship(ships, "changes_needed")

  # How many ships a project card lists (the newest ones); the count above the list is always all of them.
  SHIP_HISTORY_LIMIT = 5

  # The local date a ship counts from (submitted, or created for a draft) in the signed-in person's own time zone, "Nov 11" or
  # "Nov 11, 2025" when it is not this year. Uses the current user, so a card never loads each ship's owner.
  def project_ship_date(ship)
    stamp = ship.submitted_at || ship.created_at
    date = Game::Days.local_date(stamp, current_user.time_zone)
    date.strftime(date.year == Game::Days.local_date(Time.current, current_user.time_zone).year ? "%b %-d" : "%b %-d, %Y")
  end

  # The hours a ship is about: what staff approved once it is approved, otherwise what was coded.
  def project_ship_hours(ship) = ship_hours(ship.status_approved? ? ship.approved_seconds : ship.coded_seconds)

  # The name a project is saved under. A form that came back with an error holds the typed (unsaved) name in the project; headings and
  # titles must keep showing the saved one, or the page looks as if the rename went through.
  def project_saved_name(project) = project.name_was.presence || project.display_name

  # The add-a-project and link-Hackatime forms are the content of one modal and also plain pages. In the modal (a Turbo Frame request)
  # the content sits in the frame the dialog loads into; as a page there is no frame, so nothing is captured into it.
  def project_modal_frame(&block)
    turbo_frame_request? ? turbo_frame_tag("new_project", class: "modal__body", &block) : capture(&block)
  end

  # The picture beside a project's name on its own page (Projects::Pictures), or nil. Two small queries; the edit pages show one project.
  def project_head_picture(project)
    @project_head_pictures ||= {}
    @project_head_pictures.fetch(project.id) { @project_head_pictures[project.id] = Projects::Pictures.for([ project ])[project.id] }
  end

  # The heading of a form that is a modal in one place and a page in another: the page's h1, or the dialog's own title.
  def project_modal_heading(text)
    turbo_frame_request? ? tag.h2(text, id: "modal-title", class: "modal__title") : tag.h1(text, id: "modal-title")
  end

  # What the Hackatime dropdown can do right now: :ready (there are names to pick, or already linked ones to show), or why it is switched off:
  # :not_connected (no connection, or it needs reconnecting), :unavailable (Hackatime did not answer) or :empty (connected, nothing coded on yet).
  # The control is always the dropdown; the state only decides whether it opens (see projects/_hackatime_picker).
  def hackatime_picker_state(options:, options_ok:, linked: [], reason: nil)
    return :ready if (Array(linked) + Array(options)).any?
    return :empty if options_ok

    reason == :not_connected ? :not_connected : :unavailable
  end

  # Where "Try again" goes: the same form, marked as a second try so the page can say Hackatime still is not answering (a retry that looks
  # identical to the first failure reads as a button that did nothing).
  def hackatime_retry_path(path)
    uri = URI.parse(path.to_s)
    uri.query = Rack::Utils.parse_nested_query(uri.query).merge("retried" => "1").to_query
    uri.to_s
  end

  # ---- The project edit page (app/views/projects/edits/, app/views/project_fields/) ----

  # What the "Shipping" sentence says and where its one link goes. kind is one of :fix_ship, :continue_draft, :needs_hackatime, :ship, :view_ship, :no_time.
  ShippingLine = Data.define(:kind, :text, :link_label, :path)
  # The one next step of a project, as the projects page's cards name it (Projects::Overview): kind, label, and a path (field: the edit page's own row or tab for it).
  EditStep = Data.define(:kind, :label, :path, :field)

  EDIT_FIELD_LABELS = { "name" => "Name", "hackatime" => "Hackatime projects", "repo_url" => "Git link", "demo_url" => "Playable link", "about" => "About" }.freeze

  # Where Cancel and a finished save go: the dashboard when the player came from it, else the projects page.
  def project_edit_back_path = params[:from] == "dashboard" ? dashboard_path : projects_path

  def project_edit_back_label = params[:from] == "dashboard" ? "Back to the dashboard" : "Back to your projects"

  # The parameter that carries "came from the dashboard" through links and forms of the edit page.
  def project_edit_from = params[:from] == "dashboard" ? { from: "dashboard" } : {}

  def project_edit_return_to = params[:from] == "dashboard" ? "dashboard" : "projects"

  # The error sentence of one field ("Git link should be a link to your repository ..."), or nil.
  def project_field_error(project, attribute) = project_error_entries(project).find { |_, field| field == attribute }&.first

  # The first error in the order the page shows them: :base (the Hackatime links) when there is one, else the first of `order` that has an error.
  def project_first_error(project, order)
    return :base if project.errors[:base].any?

    order.find { |attribute| project.errors[attribute].any? }
  end

  # The tab (version c) that holds the first error: details (name, links), hackatime (a link that could not be made), more (type, idea).
  def project_edit_tab(project)
    return "details" if project.errors.attribute_names.intersect?(%i[name repo_url demo_url])
    return "hackatime" if project.errors[:base].any?
    return "more" if project.errors.attribute_names.intersect?(%i[kind idea])

    "details"
  end

  # The one sentence about shipping under the form (or nil when there is nothing to say): a ship to fix, a draft to continue, a missing
  # Hackatime project, coded time not in a ship yet, a ship waiting, or no time yet. Same order as the projects page's next step.
  def project_shipping_line(project, ships:, open_ships:, window:)
    return if project.status_archived? || Project.decision_ship(ships, "rejected")

    if (fix = Project.decision_ship(ships, "changes_needed"))
      ShippingLine.new(:fix_ship, "A reviewer asked for changes to a ship.", "Fix and ship again", new_project_ship_path(project, from: fix.id))
    elsif (draft = open_ships.find(&:status_draft?))
      ShippingLine.new(:continue_draft, "You have a draft ship.", "Continue the draft", edit_ship_path(draft))
    elsif project.hackatime_links.none?
      ShippingLine.new(:needs_hackatime, "It can't be shipped until a Hackatime project is linked.", nil, nil)
    elsif open_ships.size < Ship::MAX_OPEN && !window.empty?
      ShippingLine.new(:ship, "#{Dashboard::Duration.compact(window.seconds, pad: true)} not shipped yet.", "Go to the ship page", new_project_ship_path(project))
    elsif (waiting = open_ships.find(&:status_submitted?))
      ShippingLine.new(:view_ship, "A ship is waiting for review.", "View the ship", ship_path(waiting))
    elsif window.empty?
      ShippingLine.new(:no_time, "No coded time to ship yet.", nil, nil)
    end
  end

  # The next step of the project as the edit page's header offers it (version b): the line above when it is a ship step, else the first thing missing.
  def project_edit_next_step(project, line, ships:)
    return if project.status_archived? || Project.decision_ship(ships, "rejected")

    case line&.kind
    when :fix_ship, :continue_draft then EditStep.new(line.kind, line.link_label, line.path, nil)
    when :needs_hackatime then EditStep.new(:link_hackatime, "Link a Hackatime project", nil, "hackatime")
    else
      if project.repo_url.blank?
        EditStep.new(:add_git_link, "Add a git link", nil, "repo_url")
      elsif project.demo_url.blank?
        EditStep.new(:add_playable_link, "Add a playable link", nil, "demo_url")
      elsif line&.kind == :ship
        EditStep.new(:ship, "Ship", line.path, nil)
      elsif line&.kind == :view_ship
        EditStep.new(:view_ship, line.link_label, line.path, nil)
      end
    end
  end

  # "Game" and the first line of the idea: what the About row shows. nil when neither is set.
  def project_about_lines(project)
    kind = project.kind == "undecided" ? nil : project_kind_info(project.kind)[:name]
    [ kind, project.idea.to_s.lines.first&.squish.presence ].compact
  end

  # The names of the Hackatime projects linked to the project, from the links already loaded.
  def project_linked_names(project) = project.hackatime_links.sort_by(&:id).map(&:hackatime_project)

  # The clickable line of a folded part of the edit page: its words and a chevron (drawn with icon(), turned by CSS when the <details> is open).
  def project_edit_summary(text, **options)
    tag.summary(class: [ "disclosure__summary", "edit-summary", options.delete(:class) ].compact.join(" "), **options) do
      safe_join([ tag.span(text, class: "edit-summary__text"), tag.span(icon("chevron-down", size: 20), class: "edit-summary__chevron", "data-icon-box": "") ])
    end
  end
end
