# The public docs at /docs: the list of pages, the numbers they quote (read from the same config the game uses, so a page stays
# true when a value is tuned) and the screenshots and recordings shown in them.
module DocsHelper
  Page = Data.define(:slug, :title, :lead, :sections)

  # The docs, in reading order: one topic per address. `sections` are [id, title]; each id is an <h2> on that page, and the
  # contents list links to it. "coding-time" keeps the address the landing FAQ and the sign-up pledge already link to.
  PAGES = [
    Page.new("start", "Start here", "Battletown is a Hack Club program for teens. Code your own project, ship it, and earn prizes for the hours you put in.",
             [ %w[what-it-is What\ Battletown\ is], %w[how-it-works How\ it\ works], %w[who-can-join Who\ can\ join], %w[dates Dates], %w[help Where\ to\ get\ help] ]),
    Page.new("coding-time", "What counts as coding time", "Your hours come from Hackatime. Here is which time counts, and which does not.",
             [ %w[linking Linking\ projects], %w[art Art], %w[ai AI], %w[checked How\ hours\ are\ checked] ]),
    Page.new("shipping", "Shipping and review", "A ship sends the hours you have coded to a reviewer. Here is what it needs and what can happen.",
             [ %w[shipping Shipping], %w[needs What\ a\ ship\ needs], %w[own-work Your\ own\ work], %w[review Review] ]),
    Page.new("coins", "Coins and prizes", "Approved hours turn into coins. Coins buy prizes.",
             [ %w[earning Earning\ coins], %w[bonuses Bonuses], %w[boss The\ boss], %w[sale How\ the\ sale\ works], %w[ordering Ordering] ]),
    Page.new("github", "Committing", "New to git? GitHub Desktop puts your project on GitHub with a few buttons.",
             [ %w[install Install\ GitHub\ Desktop], %w[repository Add\ your\ project], %w[commit Commit\ about\ once\ an\ hour], %w[publish Publish\ it],
               %w[connect Connect\ it\ to\ Battletown] ]),
    Page.new("faq", "FAQ", "Short answers to the questions players ask most.",
             [ %w[time Your\ time], %w[project Your\ project], %w[prizes Prizes], %w[about About\ Battletown] ])
  ].freeze
  SLUGS = PAGES.map(&:slug).freeze

  MEDIA_DIR = Rails.root.join("config/docs_media")

  def docs_page_path(page) = page.slug == "start" ? docs_path : docs_section_path(page.slug)

  def docs_page(slug) = PAGES.find { |page| page.slug == slug }

  # A link to another docs page, by slug, with an optional section.
  def docs_link(text, slug, anchor = nil)
    path = docs_page_path(docs_page(slug))
    link_to text, anchor ? "#{path}##{anchor}" : path
  end

  def docs_previous(page)
    index = PAGES.index(page)
    PAGES[index - 1] if index.positive?
  end

  def docs_next(page) = PAGES[PAGES.index(page) + 1]

  # --- Numbers ---------------------------------------------------------------------------------------------------------------------

  def docs_game = Game::Config.current

  def docs_ship_config = Ships::Config.current

  def docs_team = Teams::Config.current

  def docs_quests = Quests::Config.current

  # "5 hours", "1 hour", "4.5 hours".
  def docs_hours(seconds)
    value = seconds / 3600.0
    text = (value % 1).zero? ? value.to_i.to_s : value.round(2).to_s
    "#{text} #{value == 1 ? 'hour' : 'hours'}"
  end

  # "15 minutes".
  def docs_minutes(seconds) = pluralize(seconds / 60, "minute")

  # "4%", "7.5%".
  def docs_percent(basis_points)
    value = basis_points / 100.0
    (value % 1).zero? ? "#{value.to_i}%" : "#{value}%"
  end

  def docs_date(date) = date.strftime("%B %-d, %Y")

  # The day the Armoury's sale ends, in Eastern time as the Armoury's own banner says it ("December 31"). Nil when there is no sale
  # running with an end date (ShopItems::Sale, config/shop_sale.yml).
  def docs_sale_end
    ends_at = ShopItems::Sale.ends_at
    ends_at.in_time_zone("America/New_York").strftime("%B %-d") if ends_at && ShopItems::Sale.live?
  end

  # The last day of the program, from the same setting onboarding counts down to.
  def docs_program_end = Date.iso8601(Rails.application.config_for(:game).dig(:onboarding, :program_ends_on).to_s)

  # --- Screenshots and recordings --------------------------------------------------------------------------------------------------
  # Each picture is listed in config/docs_media/*.yml as `slug: { kind: shot|video, width:, height:, alt: }` (width and height in
  # CSS pixels). The files are app/assets/images/docs/<slug>.webp, and for a recording app/assets/videos/docs/<slug>.mp4 with the
  # still app/assets/images/docs/<slug>-poster.webp. A slug with no entry or no file draws nothing, so a page never shows a broken
  # picture (test/integration/docs_test.rb lists the slugs the pages ask for that are missing).

  def self.media
    return @media if @media && !Rails.env.development?

    @media = MEDIA_DIR.glob("*.yml").sort.each_with_object({}) do |file, all|
      all.merge!(YAML.safe_load_file(file, symbolize_names: false) || {})
    end
  end

  def self.media_file?(path) = Rails.root.join("app/assets", path).file?

  # A screenshot. The file is twice the size it is shown at, so it stays sharp on dense screens: the list (config/docs_media) gives the
  # file's own pixel size and the page shows it at half that. The alt text says what the picture shows, in full sentences.
  def docs_shot(slug)
    entry = DocsHelper.media[slug]
    return unless entry && DocsHelper.media_file?("images/docs/#{slug}.webp")

    tag.figure(class: "docs__figure") do
      image_tag "docs/#{slug}.webp", alt: entry["alt"], width: entry["width"] / 2, height: entry["height"] / 2, loading: "lazy", decoding: "async", class: "docs__shot"
    end
  end

  # A short silent recording that plays over and over while it is on screen, like a GIF (controllers/docs_video_controller.js).
  # It has no visible controls: the whole picture is a button that pauses it, and a pause mark shows on it while it is paused.
  def docs_video(slug)
    entry = DocsHelper.media[slug]
    return unless entry && DocsHelper.media_file?("videos/docs/#{slug}.mp4")

    poster = DocsHelper.media_file?("images/docs/#{slug}-poster.webp") ? image_path("docs/#{slug}-poster.webp") : nil
    tall = entry["height"] > entry["width"]
    tag.figure(class: "docs__figure", data: { controller: "docs-video" }) do
      tag.div(class: class_names("docs__video", "docs__video--tall": tall)) do
        safe_join([
        tag.video(tag.source(src: video_path("docs/#{slug}.mp4"), type: "video/mp4"),
                  class: "docs__shot", width: entry["width"], height: entry["height"], poster: poster, muted: true, loop: true, playsinline: true,
                  preload: "none", "aria-label": entry["alt"], data: { docs_video_target: "video" }),
        tag.button(type: "button", class: "btn docs__video-toggle", hidden: true, "aria-label": "Pause the recording",
                   data: { variant: "overlay", docs_video_target: "toggle", action: "docs-video#toggle", state: "playing" })
        ])
      end
    end
  end

  # A docs page's own text, for a pop-up elsewhere in the app (the onboarding pledge shows the rules this way, so it cannot drift from /docs):
  # the page's title and its sections, rendered from the very partial /docs uses. Its links open in a new tab, so nobody leaves the page
  # they are on. Headings sit one level down (the pop-up has its own title).
  def docs_page_text(slug)
    page = docs_page(slug)
    html = render("pages/docs/#{page.slug.underscore}")
    fragment = Nokogiri::HTML.fragment(html)
    fragment.css("a[href]").each { |link| link["target"] = "_blank"; link["rel"] = "noopener" }
    fragment.css("h2").each { |heading| heading.name = "h4" }
    tag.section(class: "docs__dialog-page") do
      safe_join([ tag.h3(page.title, class: "docs__dialog-title"), tag.p(page.lead), fragment.to_html.html_safe ])
    end
  end
end
