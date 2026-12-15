# The projects rework ships three finished versions (a, b, c) of each of three things. The owner picks one of each and the others are
# deleted. This concern is the switch between them.
#
# CONTRACT
#   Slots:     :overview (/projects), :edit (/projects/:id/edit), :entry (the way from the dashboard to the projects page)
#   Helper:    project_variant(slot) in views (and controllers) returns "a", "b" or "c"
#   Default:   ProjectVariants::DEFAULTS, the one place the defaults live
#   Override:  ?overview=b, ?edit=c, ?entry=b on any page sets a cookie for that slot (project_variant_<slot>) and applies from then on.
#              The override (parameter and cookie) is honored ONLY in development or for a signed-in admin (current_user.admin?). Everyone
#              else always gets the default. A value other than a, b or c is ignored.
#   Views:     projects/index.html.erb renders projects/overviews/_<variant>.html.erb
#              projects/edit.html.erb renders projects/edits/_<variant>.html.erb
#              both dashboards render dashboard/project_entries/_<variant>.html.erb (placed by the entry agent)
#   Bar:       projects/_variant_bar.html.erb (staff styling in project_variants.css), shown only while overrides are honored
#              (project_variants_override?), on the projects pages and both dashboards; collapsible, collapsed by default on the dashboard
#
# TO SHIP: set DEFAULTS to the chosen letters (or inline the chosen partials), delete the other partials, then delete
# projects/_variant_bar.html.erb, project_variants.css, its render lines and this concern (the override goes with it).
module ProjectVariants
  extend ActiveSupport::Concern

  SLOTS = %i[overview edit entry].freeze
  LETTERS = %w[a b c].freeze
  DEFAULTS = { overview: "a", edit: "a", entry: "a" }.freeze

  included do
    helper_method :project_variant, :project_variants_override?
    before_action :remember_project_variant_params
  end

  # "a", "b" or "c" for the slot, for this request.
  def project_variant(slot)
    slot = slot.to_sym
    raise ArgumentError, "unknown slot #{slot.inspect}" unless SLOTS.include?(slot)
    return DEFAULTS.fetch(slot) unless project_variants_override?

    chosen = [ params[slot].to_s, cookies[cookie_name(slot)].to_s ].find { |value| LETTERS.include?(value) }
    chosen || DEFAULTS.fetch(slot)
  end

  # Overrides are a staff tool: development, or a signed-in admin.
  def project_variants_override?
    Rails.env.development? || (current_user.present? && current_user.admin?)
  end

  private

  def remember_project_variant_params
    return unless SLOTS.any? { |slot| params.key?(slot) } && project_variants_override?

    SLOTS.each do |slot|
      value = params[slot].to_s
      cookies[cookie_name(slot)] = { value: value, expires: 30.days.from_now, httponly: true, same_site: :lax } if LETTERS.include?(value)
    end
  end

  def cookie_name(slot) = "project_variant_#{slot}"
end
