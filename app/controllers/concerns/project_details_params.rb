# What the project forms have in common (the add-a-project modal, the edit page, the ship page and the link page): the project fields a
# person may send, the Hackatime projects they ticked (or, from an old form, typed), and the list of Hackatime projects to pick from.
module ProjectDetailsParams
  extend ActiveSupport::Concern

  # Seconds Hackatime gets to answer while a person waits on a page: a slow Hackatime must show the switched-off dropdown, not a spinner for ten.
  PICKER_TIMEOUT = 3

  private

  # status, active, guide_key and the rest are never taken from a form: they change only through the member actions.
  def project_fields
    raw = params[:project]
    attrs = raw.is_a?(ActionController::Parameters) ? raw : ActionController::Parameters.new
    attrs.permit(*Projects::SaveDetails::ALLOWED).to_h.symbolize_keys
  end

  def hackatime_fields
    raw = params[:hackatime_link]
    (raw.is_a?(ActionController::Parameters) ? raw : ActionController::Parameters.new).permit(:managed, :hackatime_project, hackatime_projects: [], shown: [])
  end

  # The names ticked in the list, or nil when the form did not carry the list (an old tab or a script): then no link is ever removed.
  def ticked_hackatime_names
    fields = hackatime_fields
    fields[:managed].to_s == "1" ? Array(fields[:hackatime_projects]) : nil
  end

  # The names the form was showing in its list (a hidden field per name): only those can be unlinked by unticking, so a link made in
  # another tab after this page loaded survives a save from the stale form. Empty when the form did not say (then nothing is unlinked).
  def shown_hackatime_names = Array(hackatime_fields[:shown]).map { |name| name.to_s.strip }.reject(&:empty?).uniq

  # The typed name (the old fallback field, no page renders it any more): still accepted from an old form or script, it only ever adds a link.
  def typed_hackatime_names = [ hackatime_fields[:hackatime_project].to_s.strip ].reject(&:empty?)

  # Every name a form is asking to have linked, ticked or typed (what to show ticked again when the page comes back with an error).
  def chosen_hackatime_names = (Array(hackatime_fields[:hackatime_projects]) + typed_hackatime_names).map { |name| name.to_s.strip }.uniq

  # The Hackatime projects to pick from. `@options_ok` false means Hackatime could not be asked (the page then shows the dropdown switched off, with the reason).
  def load_picker(project = nil)
    options = Hackatime::ProjectNames.for(current_user, project: project, timeout: PICKER_TIMEOUT)
    @options_ok = options.ok?
    @options_reason = options.reason
    @options = options.names
    @options_left_out_linked = options.left_out_linked?
    @linked = project&.persisted? ? project.hackatime_links.order(:id).pluck(:hackatime_project) : []
  end
end
