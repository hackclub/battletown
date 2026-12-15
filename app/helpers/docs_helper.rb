# The public docs at /docs: the list of pages, the numbers they quote (read from the same config the game uses, so a page stays
# true when a value is tuned) and the screenshots and recordings shown in them.
module DocsHelper
  SNIPPETS = Rails.root.join("app/views/pages/docs/snippets").freeze

  Page = Data.define(:slug, :title, :lead, :sections)

  # The docs, in reading order: one topic per address. `sections` are [id, title]; each id is an <h2> on that page, and the
  # contents list links to it. "coding-time" keeps the address the landing FAQ and the sign-up pledge already link to.
  PAGES = [
    Page.new("start", "Start here", "Battletown is a Hack Club program for teens. Code your own project, ship it, and earn prizes for the hours you put in.",
             [ %w[what-it-is What\ Battletown\ is], %w[how-it-works How\ it\ works], %w[who-can-join Who\ can\ join], %w[what-you-need What\ you\ need],
               %w[how-long How\ long\ it\ runs], %w[help Where\ to\ get\ help] ]),
    Page.new("setup", "Getting set up", "Sign up, connect Hackatime and link your project. It takes about five minutes.",
             [ %w[sign-up Sign\ up], %w[hackatime Connect\ Hackatime], %w[project Link\ your\ project], %w[github Connect\ GitHub],
               %w[sticker Your\ free\ sticker], %w[messages Messages\ from\ Battletown] ]),
    Page.new("github", "Your code on GitHub", "New to git? Put your project on GitHub and commit as you go.",
      [ [ "repository", "Make a GitHub repository" ], [ "sync", "Sync your project with the GitHub repo you just made" ], [ "commit", "Be sure to commit regularly" ],
        [ "connect", "Connect GitHub to Battletown" ] ]),
    Page.new("coding-time", "What counts as coding time", "Your hours come from Hackatime. Here is which time counts, and which does not.",
             [ %w[rules The\ short\ version], %w[linked Only\ linked\ projects\ count], %w[from-sign-up From\ the\ day\ you\ sign\ up],
               %w[not-counted What\ does\ not\ count], %w[art Art\ and\ Lapse], %w[ai AI], %w[honesty Honest\ hours] ]),
    Page.new("daily-bar", "Your day in Battletown", "The bar on your dashboard shows what to do next: code, commit, then ship.",
             [ %w[bar The\ progress\ bar], %w[commits Commit\ about\ once\ an\ hour], %w[how-to-commit How\ to\ commit], %w[goal Your\ daily\ goal] ]),
    Page.new("shipping", "Shipping", "A ship sends the hours you have coded to a reviewer. Ship early and often.",
             [ %w[when When\ to\ ship], %w[form The\ ship\ form], %w[checks Link\ checks], %w[after After\ you\ submit],
               %w[again Shipping\ the\ same\ project\ again] ]),
    Page.new("shipped-project", "What counts as a shipped project", "What your project needs before a reviewer can approve it.",
             [ %w[definition Hack\ Club's\ definition], %w[playable A\ playable\ link], %w[by-type By\ project\ type], %w[code Your\ code],
               %w[readme Your\ README], %w[screenshots Screenshots], %w[own-work Your\ own\ work], %w[other-programs Other\ programs],
               %w[checklist Before\ you\ ship] ]),
    Page.new("review", "Review", "A person on the Battletown team looks at every ship. Here is what they check and what can happen.",
             [ %w[checks What\ a\ reviewer\ checks], %w[approved Approved], %w[changes Changes\ needed], %w[rejected Rejected],
               %w[lowered When\ hours\ are\ lowered], %w[common Why\ ships\ come\ back] ]),
    Page.new("coins", "Coins", "Approved hours turn into coins. Coins buy prizes.",
             [ %w[rate The\ rate], %w[ship-often Why\ shipping\ often\ pays], %w[bonuses Bonuses], %w[example An\ example], %w[paid When\ coins\ arrive] ]),
    Page.new("boosts", "Streaks, teams and quests", "Three ways to earn more coins for the same hours.",
             [ %w[streak Streaks], %w[freeze The\ streak\ freeze], %w[team Teams], %w[quests Quests] ]),
    Page.new("boss", "The boss", "Everyone in Battletown fights one boss together. Shipping is how you hit it.",
             [ %w[damage How\ the\ boss\ takes\ damage], %w[multiplier The\ community\ bonus], %w[defeat When\ a\ boss\ falls] ]),
    Page.new("armoury", "The Armoury", "Spend your coins on prizes in the Armoury.",
             [ %w[goal Your\ goal\ prize], %w[prices Prices], %w[sale The\ sale], %w[verify Verify\ before\ you\ spend], %w[ordering Ordering], %w[orders After\ you\ order],
               %w[regions Where\ prizes\ ship], %w[grants Grants] ]),
    Page.new("rules", "The rules in short", "Every rule on one page.",
             [ %w[you You], %w[time Your\ time], %w[project Your\ project], %w[conduct Playing\ fair] ])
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

  # The coins one hour earns once the rate has fallen all the way: 8.
  def docs_low_rate
    rate = docs_game.deflated_coins_per_hour
    rate.denominator == 1 ? rate.to_i : rate.to_f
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

  # A short silent recording that loops while it is on screen (controllers/docs_video_controller.js), with a button to pause it.
  # A block of terminal commands from pages/docs/snippets/<name>.sh, with a Copy button (docs_code_controller.js) that shows once
  # the script runs. A <placeholder> in a command is marked, so it is plain what to swap for your own.
  def docs_code(name)
    lines = SNIPPETS.join("#{name}.sh").read.chomp
    marked = ERB::Util.html_escape(lines).gsub(/&lt;[a-z-]+&gt;/) { |placeholder| tag.mark(placeholder.html_safe, class: "docs__code-blank") }
    tag.div(class: "docs__code", data: { controller: "docs-code" }) do
      tag.div(class: "docs__code-bar") do
        tag.span("Terminal", class: "docs__code-name") +
          tag.button("Copy", type: "button", class: "btn btn--sm docs__code-copy", hidden: true, "aria-label": "Copy the commands",
                             data: { docs_code_target: "button", action: "docs-code#copy" })
      end + tag.pre(tag.code(marked.html_safe, data: { docs_code_target: "code" }), tabindex: 0)
    end
  end

  def docs_video(slug)
    entry = DocsHelper.media[slug]
    return unless entry && DocsHelper.media_file?("videos/docs/#{slug}.mp4")

    poster = DocsHelper.media_file?("images/docs/#{slug}-poster.webp") ? image_path("docs/#{slug}-poster.webp") : nil
    tall = entry["height"] > entry["width"]
    tag.figure(class: class_names("docs__figure docs__figure--video", "docs__figure--tall": tall), data: { controller: "docs-video" }) do
      safe_join([
        tag.video(tag.source(src: video_path("docs/#{slug}.mp4"), type: "video/mp4"),
                  class: "docs__shot", width: entry["width"], height: entry["height"], poster: poster, muted: true, loop: true, playsinline: true,
                  preload: "none", "aria-label": entry["alt"], data: { docs_video_target: "video" }),
        tag.button(type: "button", class: "docs__video-toggle", hidden: true, "aria-label": "Pause the recording",
                   data: { docs_video_target: "toggle", action: "docs-video#toggle", state: "playing" })
      ])
    end
  end
end
