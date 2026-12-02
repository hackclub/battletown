require "test_helper"

# The guard behind "Logs carry no free text" (projects/battletown/specs/contract.md). Rails writes every request's parameters to the log at INFO,
# minus the keys in config.filter_parameters (config/initializers/filter_parameter_logging.rb). A new form field or permitted key that nobody
# classified is how teen free text reached the log once (user[heard_about_other], hackatime_link[shown][]).
#
# This test reads the code for every parameter name a request can carry (what the controllers and request services read or permit, the
# form fields in the views, and the dynamic segments of the routes) and requires each one to be either
#   - matched by Rails.application.config.filter_parameters (the default, and the right answer for anything a person typed, chose or owns), or
#   - listed in test/support/log_parameter_allowlist.yml with the reason it is safe in a log (an id, an enum, a flag, a page, a sort ...).
# A new key fails here until you do one of the two. Adding to filter_parameters is almost always right; the allowlist is for values that are
# neither about the person nor typed by them.
class LogParameterClassificationTest < ActiveSupport::TestCase
  ALLOWLIST = (YAML.safe_load_file(Rails.root.join("test/support/log_parameter_allowlist.yml")) || {}).freeze
  SENTINEL = "PROBE-SENTINEL-VALUE".freeze

  CODE_GLOBS = %w[app/controllers/**/*.rb app/services/**/*.rb].freeze
  VIEW_GLOB = "app/views/**/*.erb".freeze

  # `:name` or `name:` (a lower-case word: a constant such as `Projects::ALLOWED` is not a parameter).
  SYMBOL_OR_LABEL = /(?<![:\w]):([a-z]\w*)|\b([a-z]\w*):(?!:)/

  FIELD_HELPERS = %w[
    text_field_tag hidden_field_tag text_area_tag select_tag search_field_tag check_box_tag radio_button_tag number_field_tag
    date_field_tag file_field_tag url_field_tag email_field_tag password_field_tag
  ].freeze
  FORM_BUILDER_FIELDS = %w[
    text_field text_area search_field check_box radio_button number_field date_field file_field url_field hidden_field select
    email_field password_field
  ].freeze

  # Every parameter name found by reading the code: { "name" => "where it was found" }.
  def self.discovered
    @discovered ||= begin
      found = {}
      add = ->(name, where) { found[name.to_s] ||= where if name.to_s.match?(/\A[a-z][a-z0-9_]*\z/i) }

      Dir[*CODE_GLOBS.map { |glob| Rails.root.join(glob).to_s }].sort.each do |path|
        source = File.read(path)
        where = path.delete_prefix("#{Rails.root}/")
        # The lists of permitted fields a controller keeps in a constant (PERMITTED = { "found" => %i[heard_about heard_about_other] }).
        source.scan(/\b(?:PERMITTED|ALLOWED|REQUIRED)\s*=\s*(.*?)\.freeze/m) { |(list)| list.scan(/#{SYMBOL_OR_LABEL.source}|%[iw]\[([^\]]*)\]/) { |a, b, words| words ? words.split.each { |name| add.(name, where) } : add.(a || b, where) } }
        # A service is read only when it is handed a request's params (the others use `params` for something else).
        next if path.include?("/app/services/") && !source.match?(/to_unsafe_h|ActionController::Parameters|params\.respond_to/)

        # `params` as a request reads it (a service that is handed the params, `@params[:q]`, counts too).
        source.scan(/\bparams\)?\[\s*[:"'](\w+)/) { |(name)| add.(name, where) }
        source.scan(/\bparams\.(?:dig|fetch|key\?|require|expect|slice)\(?\s*([^)\n]*)/) { |(args)| args.scan(SYMBOL_OR_LABEL) { |a, b| add.(a || b, where) } }
        # What is permitted or required, however it is nested: permit(:a, b: [], c: %i[d e]).
        each_call(source, /\.(?:permit|expect|require)\(/) do |args|
          args.scan(/#{SYMBOL_OR_LABEL.source}|%[iw]\[([^\]]*)\]/) { |a, b, list| list ? list.split.each { |name| add.(name, where) } : add.(a || b, where) }
        end
        # The controllers' own readers of a plain string param, and the nested hash a form posts.
        source.scan(/\b(?:text|text_param)\((?:params,\s*)?[:"'](\w+)/) { |(name)| add.(name, where) }
        source.scan(/\b(?:raw|fields|form)\[[:"'](\w+)/) { |(name)| add.(name, where) }
      end

      Dir[Rails.root.join(VIEW_GLOB).to_s].sort.each do |path|
        source = File.read(path)
        where = path.delete_prefix("#{Rails.root}/")
        source.scan(/\b(?:#{FIELD_HELPERS.join('|')})\(?\s*[:"']([\w\[\]#{'{'}}$@.]+)/) { |(name)| field_names(name).each { |leaf| add.(leaf, where) } }
        source.scan(/\b(?:\w+)\.(?:#{FORM_BUILDER_FIELDS.join('|')})\(?\s*:(\w+)/) { |(name)| add.(name, where) }
        source.scan(/\bform_with[^%]*?\bscope:\s*:(\w+)/) { |(name)| add.(name, where) }
      end

      Rails.application.routes.routes.each do |route|
        (route.path.required_names + route.path.optional_names).each { |name| add.(name, "config/routes.rb (path segment)") }
        route.path.spec.to_s.scan(/\*(\w+)/) { |(name)| add.(name, "config/routes.rb") }
      end
      found
    end
  end

  # "user[heard_about_other]", "hackatime_link[shown][]", "todos[#{slot}][body]" -> every real segment.
  def self.field_names(name) = name.scan(/[A-Za-z_][A-Za-z0-9_]*/).reject { |segment| segment == "slot" || segment == "position" || segment == "kind" && name.include?("\#{") }

  # Yields the argument text of each call that starts at `opener` (balanced parentheses, so a nested `permit(*LIST, a: [])` stays whole).
  def self.each_call(source, opener)
    source.scan(opener) do
      from = Regexp.last_match.end(0)
      depth = 1
      index = from
      while depth.positive? && index < source.length
        depth += 1 if source[index] == "("
        depth -= 1 if source[index] == ")"
        index += 1
      end
      yield source[from...(index - 1)]
    end
  end

  def filter = @filter ||= ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)

  def filtered?(key) = filter.filter(key.to_s => SENTINEL).fetch(key.to_s) != SENTINEL

  test "every parameter name the code reads or a form sends is filtered from the log or explained in the allowlist" do
    unclassified = self.class.discovered.reject { |key, _| filtered?(key) || ALLOWLIST.key?(key) }
    assert_empty unclassified, <<~MESSAGE
      These request parameters are neither in config.filter_parameters nor in test/support/log_parameter_allowlist.yml, so Rails would write
      their values to the production request log:
      #{unclassified.map { |key, where| "  #{key}   (found in #{where})" }.join("\n")}
      If a person types, chooses or owns the value (text, a name, a link, an address, an answer, a note, a search), add the key to
      config/initializers/filter_parameter_logging.rb. Only an id, an enum, a flag, a page, a sort or a date belongs in the allowlist, with its reason.
    MESSAGE
  end

  test "the allowlist has a reason for each key, names nothing the filter already covers and nothing that no code reads any more" do
    assert_empty ALLOWLIST.reject { |_, reason| reason.is_a?(String) && reason.strip.length >= 5 }.keys, "every allowlisted key needs a reason"
    redundant = ALLOWLIST.keys.select { |key| filtered?(key) }
    assert_empty redundant, "these are already filtered: drop them from the allowlist (#{redundant.join(', ')})"
    stale = ALLOWLIST.keys - self.class.discovered.keys
    assert_empty stale, "these keys are no longer read anywhere: drop them from the allowlist (#{stale.join(', ')})"
  end

  test "the scan sees the parameters this guard exists for" do
    %w[heard_about_other shown hackatime_projects options address_id q note].each do |key|
      assert_includes self.class.discovered.keys, key, "the scan no longer finds #{key}: its patterns need updating"
    end
  end

  test "the answers that were once missing are filtered with their real nesting" do
    nested = { "user" => { "heard_about_other" => SENTINEL, "heard_about" => SENTINEL }, "hackatime_link" => { "shown" => [ SENTINEL ], "hackatime_projects" => [ SENTINEL ] },
               "answer" => { "value" => SENTINEL, "values" => [ SENTINEL ] }, "nps" => { "score" => "9", "comment" => SENTINEL } }
    assert_not_includes filter.filter(nested).to_s, SENTINEL
  end
end
