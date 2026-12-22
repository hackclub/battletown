require "test_helper"

# Tailwind + Basecoat (app/assets/tailwind/): the site build (application.css) is linked first on every page, <body class="basecoat">
# carries the theme, and a kind is switched on by one import line there (docs/basecoat-port.md). The theme maps Basecoat's variables
# onto tokens.css. /dev/basecoat has its own build (showcase.css) with every kind.
class BasecoatTest < ActionDispatch::IntegrationTest
  require Rails.root.join("lib/basecoat_vega").to_s

  TAILWIND = Rails.root.join("app/assets/tailwind")
  THEME = TAILWIND.join("theme")
  THEME_FILES = Dir[TAILWIND.join("theme/*.css")].sort.freeze
  ENTRY = TAILWIND.join("application.css")

  def theme_css
    THEME_FILES.map { |f| File.read(f) }.join("\n")
  end

  def in_env(name)
    original = Rails.env
    Rails.env = name
    yield
  ensure
    Rails.env = original
  end

  setup do
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
  end

  teardown { Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed }

  test "the demo page is a 404 in test and production, like the style guide" do
    get "/dev/basecoat"
    assert_response :not_found

    %w[test production].each do |env|
      in_env(env) do
        get "/dev/basecoat"
        assert_response :not_found, env
      end
    end
  end

  test "every site page links the Tailwind build first and carries .basecoat on the body" do
    get root_path
    hrefs = css_select("link[rel=stylesheet]").map { |link| link["href"] }
    assert_match(/\A\/assets\/tailwind-[0-9a-f]+\.css\z/, hrefs.first)
    assert_select "body.basecoat"
    assert_select "meta[name=basecoat-kinds]"
    assert_empty Dir[Rails.root.join("app/assets/builds/*.css")], "build output in app/assets/builds would be linked on every page"
    assert_empty Dir[Rails.root.join("app/assets/stylesheets/*{tailwind,basecoat}*")]
    assert Rails.application.assets.load_path.find("tailwind.css"), "run bin/rails tailwindcss:build"
  end

  test "the meta tag lists the kinds the entry file switches on, and every kind has a bundle" do
    on = BasecoatHelper.kinds_on
    assert_equal on.sort, on.uniq.sort
    assert_empty on - BasecoatHelper.kinds_all, "a kind is imported that has no kinds/<kind>.css"
    get root_path
    assert_equal on.join(" "), css_select("meta[name=basecoat-kinds]").first["content"]
    entry = ENTRY.read
    # a kind is either imported or listed as held back, never missing
    (BasecoatHelper.kinds_all - on).each { |kind| assert_includes entry, "kinds/#{kind}.css\"; held back by", "#{kind} is neither imported nor listed in application.css" }
    showcase = TAILWIND.join("showcase.css").read
    BasecoatHelper.kinds_all.each { |kind| assert_includes showcase, "./kinds/#{kind}.css" }
  end

  test "the per-kind slices are the vendored Vega pack, cut at its section comments" do
    slices = BasecoatVega.slices(Rails.root)
    assert_equal slices.keys.sort, Dir[TAILWIND.join("vega/*.css")].map { |f| File.basename(f, ".css") }.sort
    slices.each { |name, text| assert_equal text, TAILWIND.join("vega/#{name}.css").read, "run bin/rails basecoat:split (#{name})" }
  end

  test "a kind that is on has no root class or attribute that the site's own stylesheets and templates use" do
    site_text = (Dir[Rails.root.join("app/assets/stylesheets/*.css")] + Dir[Rails.root.join("app/{views,helpers,javascript}/**/*.{erb,rb,js}")]).reject { |f| f.include?("dev/basecoat") || f.include?("basecoat_") }.map { |f| File.read(f) }.join("\n")
    roots = { "tooltip" => "data-tooltip", "dropdown-menu" => "dropdown-menu", "popover" => "popover", "kbd" => ".kbd" }
    # Kinds the site itself is ported to (docs/basecoat-port.md): its markup IS the part, and the legacy rules are gone, so the site using the class is the point.
    ported = %w[button card badge alert table progress empty dialog tabs accordion toast button-group]
    # ...but none of the legacy modifier classes may survive in markup: they have no CSS any more (a `badge--success` once rendered plain).
    legacy = /class="(?:[^"]*\s)?(?:badge--(?:primary|active|info|success|danger|warning|muted)|card--(?:cream|sky|flat|chunky|tight)|card__(?:title|media))(?=[\s"])/
    assert_no_match(legacy, site_text, "a legacy modifier class of a ported kind is still in a template")
    # fields has no single root class: the site's own .input, .field and .label are what the kind ports its controls onto, so the guard
    # skips it here and "the fields kind replaces the bare-element form defaults" below asserts the real fact for it
    (BasecoatHelper.kinds_on - ported - [ "fields" ]).each do |kind|
      root = roots.fetch(kind, kind)
      # `this.popover` in a controller is a JS property, not a class
      text = site_text.gsub("this.popover", "")
      assert_no_match(/(?<![A-Za-z0-9_-])#{Regexp.escape(root)}(?![A-Za-z0-9_-])/, text, "kind #{kind} is on but the site already uses #{root}: switch it on only with docs/basecoat-port.md")
    end
  end

  test "a ported kind has none of its old shell rules left in the site's stylesheets" do
    css = Dir[Rails.root.join("app/assets/stylesheets/*.css")].map { |f| File.read(f) }.join("\n")
    # the dialog shell lives in theme/dialog.css; the page files only style what is inside a pop-up
    assert_no_match(/^\.modal(\.modal--[a-z]+)*(\.nps-sheet)? \{/, css)
    assert_no_match(/\.modal[a-z-]*(\.[a-z-]+)*::backdrop/, css)
    assert_no_match(/^\.review-tabs[ :{]/, css)
    Dir[Rails.root.join("app/views/**/*.erb")].each do |f|
      File.read(f).scan(/<dialog[^>]*class="([^"]*)"/).flatten.each { |klass| assert_includes klass.split, "dialog", "#{f}: a <dialog> without the Basecoat dialog class" unless f.include?("dev/") }
    end
  end

  test "the fields kind replaces the bare-element form defaults: components.css styles no bare input, textarea, select or label, and every form control in the views carries its class" do
    next unless BasecoatHelper.kinds_on.include?("fields")
    # Every selector of every site stylesheet (comments cut) that names a bare form element: the form section of components.css has none at all,
    # the page stylesheets only for controls that have no Basecoat part (file, color, range, hidden, submit) or as a state (`:has(> input:checked)`).
    bare_word = /(?<![\w.#\[:-])(?:input|textarea|select|label)(?![\w-])/
    exempt = /\[type="?(?:range|file|color|hidden|submit|button)|:has\(|:checked|:focus|\.admin-boss label|__field--row label|\.timezone__body label|\.field > label|\.onboarding \.field > label|\.option-row|\.option-card/
    bare_selectors = Dir[Rails.root.join("app/assets/stylesheets/*.css")].flat_map do |file|
      css = File.read(file).gsub(%r{/\*.*?\*/}m, "")
      css.scan(/([^{};]+)\{/).flatten.map(&:strip).reject { |sel| sel.start_with?("@") || sel.match?(/\A(?:from|to|\d+%)\z/) }.flat_map { |sel| sel.split(/,(?![^(]*\))/) }.map(&:strip)
         .select { |sel| sel.match?(bare_word) && !sel.match?(exempt) && !(File.basename(file) != "components.css" && sel.match?(/\[type=/)) }.map { |sel| "#{File.basename(file)}: #{sel}" }
    end
    assert_empty bare_selectors, "a stylesheet styles a bare form element; give the control its Basecoat class and style the class"
    # Every control in the views carries its class: markup written by hand ...
    bare = Dir[Rails.root.join("app/views/**/*.erb")].flat_map do |file|
      next [] if file.include?("dev/basecoat")
      File.read(file).scan(/<(?:input|textarea|select|label)\b(?:[^>"']|"[^"]*"|'[^']*')*>/m).reject { |tag| tag.match?(/type="(?:hidden|file|range|submit|button)"|class="[^"]*\b(?:input|textarea|select|label)\b|<%=/) }.map { |tag| "#{file.delete_prefix(Rails.root.to_s)}: #{tag[0, 60]}" }
    end
    assert_empty bare, "form controls without their Basecoat class"
    # ... and controls built by Rails helpers (the radios and checkboxes of the onboarding option rows are the option-rows part, not this kind).
    helpers = /(?:\b(?:f|form|builder)\.|<%=\s*)(?:text_field|email_field|number_field|url_field|password_field|search_field|time_field|date_field|datetime_field|tel_field|text_area|collection_select|time_zone_select|check_box|radio_button|label|select)(?:_tag)?\b(?!\s*[\[.])(?:[^%]|%(?!>))*%>/m
    built = (Dir[Rails.root.join("app/views/**/*.erb")] + Dir[Rails.root.join("app/helpers/**/*.rb")]).flat_map do |file|
      next [] if file.include?("dev/basecoat") || file.end_with?("onboardings/_choice_group.html.erb")
      File.read(file).scan(helpers).reject { |call| call.match?(/class:\s*[^,}]*\b(?:input|textarea|select|label)\b|class:\s*"?\#\{/) || call.match?(/\A<%=\s*(?:label|select)\b(?!_tag)/) }.map { |call| "#{file.delete_prefix(Rails.root.to_s)}: #{call[0, 70]}" }
    end
    assert_empty built, "form controls built by a helper without their Basecoat class"
  end

  test "no utility class built into the site build is a class the site's stylesheets define" do
    built = Rails.root.join("vendor/assets/builds/tailwind.css").read
    # The braces of the first `@layer tw-utilities{ ... }` block only (the build goes on with other layers after it, and a greedy match once read all of them).
    start = built.index("@layer tw-utilities{")
    block = ""
    if start
      depth = 0
      built[start..].each_char.with_index do |char, index|
        depth += 1 if char == "{"
        depth -= 1 if char == "}"
        next unless depth.zero?

        block = built[(start + "@layer tw-utilities{".size)...(start + index)]
        break
      end
    end
    utilities = block.gsub(/url\([^)]*\)|"[^"]*"/, "").scan(/\.([a-z][a-z0-9_-]*)/).flatten.uniq
    site = Dir[Rails.root.join("app/assets/stylesheets/*.css")].map { |f| File.read(f) }.join("\n")
    clash = utilities.select { |klass| site.match?(/\.#{Regexp.escape(klass)}(?![A-Za-z0-9_-])/) }
    assert_empty clash, "utilities that restyle existing pages: #{clash.inspect}"
  end

  test "the theme points at tokens.css and copies no color" do
    css = theme_css
    theme = css.gsub(%r{/\*.*?\*/}m, "").gsub(/url\('data:[^']*'\)/, "") # comments, and the data-URI icons that cannot read custom properties
    assert_empty theme.scan(/#\h{3,8}\b/), "use var(--color-...) tokens, not hex values"
    assert_empty theme.gsub(/rgb\(0 0 0 \/ [\d.]+\)/, "").scan(/\brgba?\(|\bhsla?\(|\boklch\(/) # black hover steps, as components.css has

    referenced = theme.scan(/var\((--(?:color|radius|font|text|leading|edge)[a-z0-9-]*)\)/).flatten.uniq
    # names this file defines itself for Tailwind, or that Tailwind and Basecoat supply
    own = theme.scan(/^\s*(--[a-z0-9-]+)\s*:/).flatten
    missing = referenced.reject { |name| DesignSystem::Tokens.find(name) || own.include?(name) }
    assert_empty missing, "the theme refers to tokens that tokens.css does not define"
  end

  test "the house rules are in the theme: white on pink, flat fills, hard shadows only, no gradients" do
    css = theme_css.gsub(%r{/\*.*?\*/}m, "")
    assert_match(/--primary:\s*var\(--color-primary\)/, css)
    assert_match(/--primary-foreground:\s*var\(--color-surface\)/, css)
    assert_equal "#ffffff", DesignSystem::Tokens.resolve("--color-surface")
    assert_no_match(/--primary-foreground:\s*var\(--color-primary-contrast\)/, css, "cream text on pink; the owner wants white")
    assert_no_match(/gradient\(/, css)
    # every box-shadow is hard: an inset fill, none, or offsets with a zero blur
    # One named exception keeps the site's soft --shadow-md for pixel parity, logged as an open pick: the card variant "plate" (the feedback page sheet
    # over a painted scene). No other rule may use it.
    soft_ok = [ '.card[data-variant="plate"]' ]
    soft = "box-shadow: var(--shadow-md)"
    css.scan(/([^{}]+)\{([^}]*)\}/).each do |selector, body|
      next unless body.include?(soft)
      assert soft_ok.any? { |ok| selector.include?(ok) }, "only the plate card may keep the soft --shadow-md: #{selector.strip}"
    end
    css.scan(/([^{}]+)\{([^}]*)\}/).each do |selector, body|
      body = body.sub(soft, "") if soft_ok.any? { |ok| selector.include?(ok) }
      body.scan(/box-shadow:\s*([^;]+);/).flatten.each do |shadow|
        # var(--shadow-sm) is the site's own card shadow token (soft, navy-tinted), kept by the surfaces package for pixel parity
        assert(shadow.start_with?("inset", "none", "var(--shadow-sm)", "var(--progress-shadow, inset") || shadow.match?(/\A(?:0|0?\.?\d*r?em) (?:0?\.?\d+r?em) 0 /) || shadow.match?(/\A0\.25rem 0\.25rem 0 /), "soft or odd shadow: #{shadow}")
      end
    end
    assert_match(/option-row:has\(> input:checked\)[^}]*background: var\(--color-blue\)[^}]*color: var\(--color-surface\)/, css, "a picked option is solid blue with white text")
  end

  test "the chevron icon is drawn in the muted text color" do
    muted = DesignSystem::Tokens.resolve("--color-text-muted").delete("#")
    assert_includes THEME.join("core.css").read, "stroke=\"%23#{muted}\""
  end

  test "the demo view uses no inline style or script, so the CSP keeps working" do
    view = Rails.root.join("app/views/dev/basecoat/show.html.erb").read
    assert_no_match(/\sstyle=/, view)
    assert_no_match(/\son[a-z]+=/, view)
    assert_no_match(/<script/, view)
  end

  test "the onboarding pages link no whole-library stylesheet of their own and no theme rule skips them (they are a named ground)" do
    assert_not Rails.root.join("app/assets/tailwind/onboarding_legacy.css").exist?
    assert_no_match(/onboarding_legacy/, Rails.root.join("app/views/onboardings/_frame.html.erb").read)
    Dir[Rails.root.join("app/assets/tailwind/theme/*.css")].each do |file|
      assert_no_match(/:not\([^)]*:has\(\.onboarding-page\)/, File.read(file), "#{File.basename(file)}: the onboarding ground is a named block, never an exception")
    end
  end

  test "Basecoat is vendored at its recorded version with its license" do
    assert_match(/basecoat-css 1\.3\.0 \(MIT/, Rails.root.join("vendor/basecoat/VERSION").read)
    assert_match(/MIT License/, Rails.root.join("vendor/basecoat/LICENSE.md").read)
    assert Rails.root.join("vendor/javascript/basecoat.js").exist?
  end
end
