module ApplicationHelper
  TITLE_BRAND = "Battletown".freeze

  DEFAULT_META_DESCRIPTION = "Battletown is a Hack Club program for teens aged 13 to 18. Build projects, take down the boss with the community and earn prizes.".freeze

  def default_meta_description = DEFAULT_META_DESCRIPTION

  # A YSWS import route of one program: ysws_route(program, :rules) is crescent_rules_path or terra_rules_path (routes.rb makes one set per program).
  def ysws_route(program, name, *args) = public_send("#{program.key}_#{name}_path", *args)

  # The Terra bonus in plain words, from a YswsImport::Milestone::Promise value (the numbers are config/game.yml's): "ship 10 hours here for 15 coins".
  NBSP = "\u00A0".freeze

  # "15 coins" and "10 hours" with a no-break space, so a wrapped line never strands the number from its word.
  def terra_coins_text(promise) = "#{promise.coins}#{NBSP}#{'coin'.pluralize(promise.coins)}"

  # "you get 15 coins" as one unbreakable piece, so the last line of the sentence is never just "15 coins.".
  def terra_you_get_text(promise) = "you#{NBSP}get#{NBSP}#{terra_coins_text(promise)}"

  def terra_hours_text(promise) = "#{promise.hours_needed}#{NBSP}#{'hour'.pluralize(promise.hours_needed)}"

  # Approved hours so far, one decimal and no trailing zero: 0, 4.5, 10.
  def terra_hours_done_text(promise) = number_with_precision(promise.hours_done, precision: 1, strip_insignificant_zeros: true)

  # An absolute URL on the app's public address (APP_URL), for link previews, which must not be relative.
  def public_url(path) = "#{Notifications::Links.base}#{path}"

  # The <title> for the layout: "<Page> - Battletown" when the view set one with `content_for :title, "<Page>"`, for
  # everyone (every page needs a title that says what it is, so the visitor steps of onboarding get theirs too). With no
  # page name, signed-out visitors get the bare brand (the landing page) and signed-in users "Home - Battletown". Views
  # pass only the page name; the brand is added here.
  def page_title
    # content_for escapes what it is given and the layout escapes the whole title again, so "You're in!" would show
    # as "You&#39;re in!" in the tab: unescape once here and let the layout do the one escape.
    page = content_for(:title).presence
    return TITLE_BRAND if page.nil? && !signed_in?

    "#{page ? CGI.unescapeHTML(page.to_s) : 'Home'} - #{TITLE_BRAND}"
  end

  # The one arrow icon, drawn as on the landing page's call to action (a bold chevron on a 41.778 x 42 box, the shape centered in it).
  # Every arrow inside a button uses it; `css_class` sets the size rule that applies to it (cta__arrow, btn__arrow).
  def arrow_icon(css_class)
    tag.svg(tag.path(d: "M4 21H37.778M20.778 38L37.778 21L20.778 4", fill: "none", stroke: "currentColor", "stroke-width": 8, "stroke-linecap": "round", "stroke-linejoin": "round"),
            class: css_class, viewBox: "0 0 41.778 42", "aria-hidden": "true", focusable: "false")
  end

  # Whether the request is on one of the path prefixes in `section` (a path or a list of them): the page itself or anything below it.
  def nav_current?(section)
    Array(section).any? { |prefix| request.path == prefix || request.path.start_with?("#{prefix}/") }
  end

  # A header link that says which page you are on: aria-current="page" on the current section, so screen readers and
  # the stylesheet agree. `section` is the path prefix (or a list of them) that counts as "this page": the link's own
  # path by default, and "/profile" plus "/players" for the Profile link, since a player's page is a profile too.
  # `css` adds a class of its own and `html` more attributes (the account menu's items).
  def nav_link(label, path, section: path, css: nil, **html)
    current = nav_current?(section)
    link_to label, path, class: [ css, ("is-current" if current) ].compact.presence, "aria-current": ("page" if current), **html
  end

  # The one link to Hack Club's global terms and privacy policy (Legal::URL): same tab, no referrer, and its text is its name.
  def legal_link(text = Legal::LINK_TEXT, **options)
    link_to text, Legal::URL, rel: "noopener noreferrer", **options
  end
end
