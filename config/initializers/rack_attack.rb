class Rack::Attack
  # Counters live in an explicit store so throttling never depends on the Rails.cache default. Production
  # shares one PostgreSQL table (`throttle_counters`, PostgresCounterStore: one statement per count) across
  # processes and restarts, wrapped so a database outage fails open instead of returning 500s. Development
  # and test keep an in-process MemoryStore (Rails.cache is a null store in test).
  cache.store = Rails.env.production? ? FailOpenCacheStore.new(PostgresCounterStore.new) : ActiveSupport::Cache::MemoryStore.new(size: 4.megabytes)

  # req.ip is overridden (config/initializers/rack_attack_client_ip.rb) to match request.remote_ip: the
  # right-most X-Forwarded-For address that is not a trusted proxy, so a client-supplied header value cannot
  # be used to dodge these limits. Private ranges are always trusted; list a public CDN or load balancer
  # in the TRUSTED_PROXIES env var, otherwise all visitors share the proxy's address.
  # The path as the router and OmniAuth will read it: percent-escapes decoded (Rails routes /admin/bosses/%31 to id 1), lower case
  # (OmniAuth matches its paths case-insensitively), repeated slashes squeezed. A throttle that matches the raw path is walked
  # around by changing the case, adding a slash or escaping a character.
  def self.path_of(req) = Rack::Utils.unescape_path(req.path).scrub.downcase.squeeze("/")

  # The admin MCP endpoint (POST /admin/mcp), with or without a trailing slash.
  def self.admin_mcp?(req) = path_of(req).chomp("/") == "/admin/mcp"

  # A file upload form: Rack parses multipart/mixed and multipart/related bodies into params just like multipart/form-data.
  def self.multipart?(req) = req.media_type.to_s.start_with?("multipart/")

  # Sign-in starts are a person pressing a button, but a classroom or a club shares one address (and one NAT) and a whole
  # room signs in within the same minute, so the limit is per-room sized, not per-person sized.
  throttle("auth/ip", limit: 60, period: 1.minute) do |req|
    path = path_of(req)
    req.ip if req.post? && (path.start_with?("/auth/") || path == "/dev_login")
  end

  # The landing email box stores an address per press: a small human-sized limit per address (a classroom shares one, so not tiny).
  throttle("signup-leads/ip", limit: 30, period: 1.minute) do |req|
    req.ip if req.post? && path_of(req).chomp("/") == "/signup_leads"
  end

  # Hackatime linking: the callback is a GET (the POST that starts it is covered by auth/ip above), and connect /
  # disconnect are the only calls that reach out to Hackatime, so keep them to a small, human-sized rate.
  throttle("hackatime/ip", limit: 20, period: 1.minute) do |req|
    req.ip if req.path == "/auth/hackatime/callback" || (req.path == "/hackatime" && !req.get?)
  end

  # GitHub linking (the commit pop-up): its callback and "Check again" reach out to GitHub. Per address the limit is generous, because a classroom shares one
  # address and every pupil presses Check again after their first commit (120 a minute is still far below any GitHub limit, which counts each player's own
  # token); the human-sized limit is per signed-in person, below. A person with no session is counted by the address only.
  throttle("github/ip", limit: 120, period: 1.minute) do |req|
    req.ip if req.path == "/auth/github/callback" || (req.path == "/dashboard/commit/check" && req.post?)
  end

  throttle("github/user", limit: 20, period: 1.minute) do |req|
    req.session["user_id"].to_s.presence if req.path == "/auth/github/callback" || (req.path == "/dashboard/commit/check" && req.post?)
  end

  # Notification preferences and the profile display name: saving is a human-sized action, so a small limit per address.
  throttle("settings/ip", limit: 20, period: 1.minute) do |req|
    req.ip if %w[/settings/notifications /settings/profile].include?(req.path) && !req.get?
  end

  # The live boss stage polls GET /boss/fighters every 30 seconds per open tab (boss_fighters_controller.js, which also never asks more
  # than once in 5 seconds). Per signed-in person, not per address, so a classroom behind one address does not share the allowance;
  # a person with no session is not counted here (the controller sends them away).
  throttle("boss-fighters/user", limit: 12, period: 1.minute) do |req|
    req.session["user_id"].to_s.presence if req.get? && path_of(req) == "/boss/fighters"
  end

  # Player profile pages and their pictures (/players/<slug>, /players/<slug>/avatar). The picture route reads a database row on every
  # first load and revalidation, and a stage of circles asks for one per circle, so the limit is generous. Per signed-in person, not
  # per address, so a classroom behind one address does not share it (and a person with no session is not counted: the controller
  # sends them away before it looks the slug up).
  throttle("players/user", limit: 240, period: 1.minute) do |req|
    req.session["user_id"].to_s.presence if req.get? && path_of(req).match?(%r{\A/players/[^/]+(?:/avatar)?/?\z})
  end

  # The in-app NPS prompt (Orpheus): answering and sending it away are human-sized, so a small limit per signed-in person; a classroom
  # shares one address, so the per-address limit is larger. Both are counted by name only.
  throttle("nps/user", limit: 10, period: 1.minute) do |req|
    req.session["user_id"].to_s.presence if req.post? && %w[/nps /nps/dismiss].include?(path_of(req).chomp("/"))
  end
  throttle("nps/ip", limit: 60, period: 1.minute) do |req|
    req.ip if req.post? && %w[/nps /nps/dismiss].include?(path_of(req).chomp("/"))
  end

  # The feedback page's send (POST /feedback): the same human-sized limits as the prompt, counted on their own.
  throttle("feedback/user", limit: 10, period: 1.minute) do |req|
    req.session["user_id"].to_s.presence if req.post? && path_of(req).chomp("/") == "/feedback"
  end
  throttle("feedback/ip", limit: 60, period: 1.minute) do |req|
    req.ip if req.post? && path_of(req).chomp("/") == "/feedback"
  end

  # Team invite links (/team/join/<token>): a person opens one link, maybe twice; a script guessing tokens is stopped long
  # before it matters (tokens are 96 random bits). Team changes (create, rename, new link, leave) are human-sized too.
  throttle("team/ip", limit: 30, period: 1.minute) do |req|
    req.ip if req.path.start_with?("/team/join/") || (req.path.start_with?("/team") && !req.get?)
  end

  # The invite pop-up asks for the team's link once when it opens: a small limit per signed-in person.
  throttle("crew-invites/user", limit: 20, period: 1.minute) do |req|
    req.session["user_id"].to_s.presence if req.post? && path_of(req).start_with?("/team/invites")
  end

  # Plinko: dropping a ball, opting in and getting a new nickname are human-sized actions (a ball is also limited by the
  # bank), so a limit per address that still leaves room for several people behind one shared network address.
  throttle("plinko/ip", limit: 120, period: 1.minute) do |req|
    req.ip if req.path.start_with?("/plinko") && !req.get?
  end

  # Staff user management (/admin/users): adjustments, notes and their confirm steps are human-sized, so a small limit per
  # address stops a stuck script or a stolen session from rewriting ledgers. Reading the list and a person's page has a
  # roomier limit of its own (it is how an attacker would trawl teenagers' details). Staff are a handful of people behind
  # one or two addresses; both limits are far above real use.
  throttle("admin_users_write/ip", limit: 30, period: 1.minute) do |req|
    req.ip if req.path.start_with?("/admin/users") && !req.get? && !req.head?
  end
  throttle("admin_users_read/ip", limit: 120, period: 1.minute) do |req|
    req.ip if req.path.start_with?("/admin/users") && (req.get? || req.head?)
  end

  # Ship screenshots (flag `ship_screenshots`, config/game.yml `ship_screenshots:`): a ship form post that carries files.
  # The size check runs here, on the Content-Length header, BEFORE Rails reads or parses the body, so an oversized upload
  # costs nothing but the 413. A multipart post with NO Content-Length (a chunked body, which no browser form sends) is
  # refused the same way, because Rack would otherwise spool the whole body to disk before the app could look at it; the
  # per-file limit is checked again on the temp file in ShipImages::Processor. A format suffix or a trailing slash does not
  # get around the path match (Rails routes /ships/5.json to the same action). Uploads are also limited per address. The same rules cover
  # POST /ships/:id/images (a screenshot added to a ship waiting for review while the Unified YSWS push is on).
  SHIP_FORM_PATH = %r{\A/{0,3}(?:projects/\d+/ships|ships/\d+(?:/images)?)(?:\.\w+)?/?\z}
  SIZE_RULE = "ship-images/size".freeze

  def self.ship_upload?(req)
    (req.post? || req.patch? || req.put?) && path_of(req).match?(SHIP_FORM_PATH) && multipart?(req)
  end

  blocklist(SIZE_RULE) do |req|
    ship_upload?(req) && (req.content_length.nil? || req.content_length.to_i > ShipImages::Config.current.max_request_bytes)
  end

  # Shop item pictures (/admin/shop, config/game.yml `shop_items:`): the same early size check for the admin form that carries a
  # picture, so an oversized or chunked multipart body is refused before Rails parses it. Every non-GET under /admin/shop is
  # also rate limited per address.
  ADMIN_SHOP_PATH = %r{\A/{0,3}admin/shop(?:/[a-z0-9_]*)*/?\z}
  SHOP_SIZE_RULE = "admin-shop/size".freeze

  def self.shop_upload?(req)
    (req.post? || req.patch? || req.put?) && path_of(req).match?(ADMIN_SHOP_PATH) && multipart?(req)
  end

  blocklist(SHOP_SIZE_RULE) do |req|
    shop_upload?(req) && (req.content_length.nil? || req.content_length.to_i > ShopItems::Config.current.max_request_bytes)
  end

  throttle("admin-shop/ip", limit: 60, period: 1.minute) do |req|
    req.ip if path_of(req).match?(ADMIN_SHOP_PATH) && !req.get? && !req.head?
  end

  # Boss pictures (/admin/bosses/images, config/game.yml `boss_art:`): the same early size check and per-address write limit as the shop, for
  # EVERY path under /admin/bosses (the chain page, the library, the name list, the settings), so a new route there is covered without a rule.
  # The size cap is the whole request, sized for a full upload (`max_files_per_upload` pictures of `max_upload_bytes` each); the names and
  # settings forms are urlencoded, so the multipart check never applies to them, only the write limit does.
  ADMIN_BOSS_PATH = %r{\A/{0,3}admin/bosses(?:/[a-z0-9_]*)*/?\z}
  BOSS_SIZE_RULE = "admin-bosses/size".freeze

  def self.boss_upload?(req)
    (req.post? || req.patch? || req.put?) && path_of(req).match?(ADMIN_BOSS_PATH) && multipart?(req)
  end

  blocklist(BOSS_SIZE_RULE) do |req|
    boss_upload?(req) && (req.content_length.nil? || req.content_length.to_i > Bosses::ArtConfig.current.max_request_bytes)
  end

  throttle("admin-bosses/ip", limit: 60, period: 1.minute) do |req|
    req.ip if path_of(req).match?(ADMIN_BOSS_PATH) && !req.get? && !req.head?
  end

  self.blocklisted_responder = lambda do |request|
    if request.env["rack.attack.matched"] == SIZE_RULE
      limits = ShipImages::Config.current
      [ 413, { "content-type" => "text/plain; charset=utf-8" },
        [ "That upload is too big. Each screenshot can be up to #{limits.max_upload_bytes / 1_000_000.0} MB and a ship can have #{limits.max_files}.\n" ] ]
    elsif request.env["rack.attack.matched"] == SHOP_SIZE_RULE
      [ 413, { "content-type" => "text/plain; charset=utf-8" },
        [ "That picture is too big. The limit is #{ShopItems::Config.current.max_upload_bytes / 1_000_000.0} MB.\n" ] ]
    elsif request.env["rack.attack.matched"] == BOSS_SIZE_RULE
      art = Bosses::ArtConfig.current
      [ 413, { "content-type" => "text/plain; charset=utf-8" },
        [ "That upload is too big. Each picture can be up to #{art.max_upload_bytes / 1_000_000.0} MB and you can add #{art.max_files_per_upload} at a time.\n" ] ]
    else
      [ 403, { "content-type" => "text/plain; charset=utf-8" }, [ "Forbidden\n" ] ]
    end
  end

  throttle("ship-images/ip", limit: ->(_req) { ShipImages::Config.current.uploads_per_10_minutes }, period: 10.minutes) do |req|
    req.ip if ship_upload?(req)
  end

  # The ship form's automatic checks (GET /projects/:id/ship_checks): each one can ask GitHub and the playable link's host, so a person gets a modest number a minute
  # (the person is read from the session; no session, no throttle, and the controller answers 404 to a stranger anyway).
  throttle("ship-checks/user", limit: 30, period: 1.minute) do |req|
    req.session["user_id"].to_s.presence if req.get? && path_of(req).match?(%r{\A/{0,3}projects/\d+/ship_checks(?:\.\w+)?/?\z})
  end

  # Adding projects (POST /projects, the "Add a project" modal): there is no cap on the total, so each person gets a modest number of new projects an hour (the person is read from the session; no session, no throttle).
  throttle("projects-create/user", limit: 30, period: 1.hour) do |req|
    req.session["user_id"].to_s.presence if req.post? && path_of(req).match?(%r{\A/{0,3}projects(?:\.\w+)?/?\z})
  end

  # Staff project reviews (POST /admin/projects/:id/ok|flag|clear|note): a person clicking a button, so a modest limit per
  # address keeps a stuck script or a stolen session from writing history in bulk. Reading the queue is not limited here.
  throttle("admin_project_reviews/ip", limit: 30, period: 1.minute) do |req|
    req.ip if req.post? && path_of(req).match?(%r{\A/admin/projects/\d+/(?:ok|flag|clear|note)(?:\.\w+)?/?\z})
  end

  # Every other staff write (ship decisions that pay coins, reveal of a survey writer, dissolving a team, merch claims, flags,
  # quests, bosses ...): a person clicking buttons. The specific limits above are stricter for their own paths; this one is the
  # floor for all of /admin, so a stolen session or a stuck script cannot change things in bulk.
  throttle("admin_writes/ip", limit: 120, period: 1.minute) do |req|
    req.ip if !req.get? && !req.head? && path_of(req).start_with?("/admin/") && !admin_mcp?(req)
  end

  # The admin MCP server (POST /admin/mcp, Admin::McpController): a Claude session makes many calls in a row, so it has its own bucket instead of the
  # floor above. The controller also limits each token (REQUESTS_PER_MINUTE); this one stops a flood of bad tokens from one address.
  throttle("admin_mcp/ip", limit: 300, period: 1.minute) do |req|
    req.ip if admin_mcp?(req)
  end

  # Email unsubscribe links (GET shows the page, POST acts): human-sized, and a small limit keeps token guessing and
  # scanner floods cheap. Its own bucket, so a flood here never uses up anything else.
  throttle("email_unsubscribe/ip", limit: 20, period: 1.minute) do |req|
    req.ip if req.path.start_with?("/email/unsubscribe/") && req.get?
  end
  # The one-click POST (RFC 8058) comes from mail providers' shared addresses, and a refused one is an unsubscribe that
  # silently did not happen: its own, much larger bucket.
  throttle("email_unsubscribe_post/ip", limit: 600, period: 1.minute) do |req|
    req.ip if req.path.start_with?("/email/unsubscribe/") && req.post?
  end

  # Hack Club's data-deletion service calls /api/privacy/* from a few addresses: a generous limit of its own, kept
  # out of the general throttle below so a burst of requests there can never block it.
  throttle("privacy/ip", limit: 120, period: 1.minute) do |req|
    req.ip if req.path.start_with?("/api/privacy/")
  end

  ORDER_EXPORT_PATH = %r{\A/{1,3}admin/orders/export(?:\.\w+)?/?\z}

  # Orders. Placing one is a person clicking a button: a per-person limit per hour (config/orders.yml, default 10) keeps a
  # script from hammering the shop lock (the person is read from the session; no session, no throttle here, and the order
  # service needs a signed-in person anyway). Staff changes (hold, ship, cancel, note ... and the CSV export) have their own
  # limits per address, so a runaway script or a stuck double click loop cannot flood the history.
  throttle("orders/user", limit: ->(_req) { Orders::Config.current.orders_per_hour }, period: 1.hour) do |req|
    req.session["user_id"].to_s.presence if req.post? && req.path.match?(%r{\A/{1,3}shop/orders(?:\.\w+)?/?\z})
  end
  # Changing the choices on an order (colour, size) settles coins through the ledger each time: a per-person limit per hour (config/orders.yml,
  # `option_changes_per_hour`) keeps a script from flipping an order back and forth.
  throttle("order-options/user", limit: ->(_req) { Orders::Config.current.option_changes_per_hour }, period: 1.hour) do |req|
    req.session["user_id"].to_s.presence if !req.get? && !req.head? && path_of(req).match?(%r{\A/shop/orders/\d+/options(?:\.\w+)?/?\z})
  end
  throttle("admin_orders/ip", limit: ->(_req) { Orders::Config.current.staff_actions_per_minute }, period: 1.minute) do |req|
    req.ip if !req.get? && !req.head? && req.path.match?(%r{\A/{1,3}admin/orders(?:/|\.|\z)}) && !req.path.match?(ORDER_EXPORT_PATH)
  end
  throttle("admin_orders_export/ip", limit: ->(_req) { Orders::Config.current.exports_per_10_minutes }, period: 10.minutes) do |req|
    req.ip if req.post? && req.path.match?(ORDER_EXPORT_PATH)
  end

  # Shipping addresses (config/orders.yml). Loading the saved addresses for the checkout (GET /shop/addresses) reads them from Hack Club
  # Auth with the player's stored token, so it has a limit per person (the session's user id; no session, no throttle here, the endpoint
  # sends them to sign in).
  throttle("address_load/user", limit: ->(_req) { Orders::Config.current.address_loads_per_10_minutes }, period: 10.minutes) do |req|
    req.session["user_id"].to_s.presence if (req.get? || req.head?) && path_of(req).match?(%r{\A/shop/addresses(?:\.\w+)?/?\z})
  end
  # Opening a full address as staff is limited per staff member per hour, on top of the general staff limit per address.
  throttle("admin_address_reveals/user", limit: ->(_req) { Orders::Config.current.address_reveals_per_hour }, period: 1.hour) do |req|
    req.session["user_id"].to_s.presence if req.post? && req.path.match?(%r{\A/{1,3}admin/orders/\d+/address/reveal(?:\.\w+)?/?\z})
  end

  # Static files and pictures. The content-hashed /assets, a boss's picture (/bosses/:id/art) and a shop item's or choice's picture
  # (/shop/items/:key/image, /shop/items/:key/options/:group_key/:option_key/image) are fetched by every page, so they must not use up the
  # per-address allowance of the pages themselves (a classroom behind one address would lock itself out just by loading the shop). They are
  # read-only, so only GET and HEAD qualify, matched on the path as the router reads it.
  MEDIA_PATH = %r{\A/(?:assets/|bosses/\d+/art\z|shop/items/[a-z0-9_]{1,60}(?:/options/[a-z0-9_]{1,40}/[a-z0-9_]{1,40})?/image\z)}

  def self.media?(req) = (req.get? || req.head?) && path_of(req).match?(MEDIA_PATH)

  # The two pictures come out of the database, so they keep a limit of their own: far above any real use (a page of 30 shop
  # pictures for a whole classroom, revalidated by ETag) but not unlimited. /assets are plain files and have none.
  throttle("media/ip", limit: 6000, period: 5.minutes) do |req|
    req.ip if media?(req) && !path_of(req).start_with?("/assets/")
  end

  # The dashboard's timing beacon (POST /dashboard/timing): a few numbers, once a page view. A bigger or unsized body is refused before Rails
  # parses it, and it has a limit of its own so it never uses up the pages' allowance below.
  TIMING_PATH = %r{\A/dashboard/timing(?:\.\w+)?/?\z}
  TIMING_MAX_BYTES = 1024

  def self.timing?(req) = path_of(req).match?(TIMING_PATH)

  blocklist("dashboard-timing/size") do |req|
    req.post? && timing?(req) && (req.content_length.nil? || req.content_length.to_i > TIMING_MAX_BYTES)
  end

  throttle("dashboard-timing/ip", limit: 300, period: 1.minute) do |req|
    req.ip if timing?(req)
  end

  # Everything else, per address. Sized for a classroom or a club sharing one address (30 people on a few pages each in five
  # minutes), well above one person and well below a flood.
  throttle("req/ip", limit: 1500, period: 5.minutes) do |req|
    req.ip unless media?(req) || timing?(req) || req.path.start_with?("/assets/", "/up", "/api/privacy/")
  end

  # What a throttled visitor sees: a plain page in the app's look (public/429.html, the same static page style as the other
  # error pages) and, for a script or a fetch that asked for JSON, a small JSON body. Both carry Retry-After, the number of
  # seconds until the counting window ends, which is the honest wait.
  module ThrottledResponse
    HEADERS = { "cache-control" => "no-store" }.freeze

    def self.call(request)
      wait = retry_after(request)
      if json?(request)
        body = { error: "rate_limited", message: "Too many requests. Please wait #{wait_words(wait)} and try again.", retry_after: wait }.to_json
        [ 429, HEADERS.merge("content-type" => "application/json; charset=utf-8", "retry-after" => wait.to_s), [ body ] ]
      elsif request.env["rack.attack.matched"] == "address_load/user"
        [ 429, HEADERS.merge("content-type" => "text/html; charset=utf-8", "retry-after" => wait.to_s), [ address_card(wait, request) ] ]
      else
        [ 429, HEADERS.merge("content-type" => "text/html; charset=utf-8", "retry-after" => wait.to_s), [ page ] ]
      end
    end

    # The address card loads into a turbo-frame, which only shows a response that holds a frame of the same id (else it says "Content
    # missing"): so the limit on GET /shop/addresses answers with that frame and one line, not the full page.
    # The Armoury's "Ship to" (purpose=browse) loads into its own frame, "ship-to-card": answering it with the other frame's id is the same
    # "Content missing". Its line is the card's own small text, with a Try again link that reloads the frame.
    def self.address_card(wait, request = nil)
      if request&.params&.[]("purpose") == "browse"
        %(<turbo-frame id="ship-to-card" class="ship-to__card"><p class="small" id="ship-to-throttled">Too many tries. Please wait #{wait_words(wait)} and <a href="/shop/addresses?purpose=browse" data-turbo-prefetch="false">try again</a>.</p></turbo-frame>)
      else
        %(<turbo-frame id="address-card" class="address-step__card"><p id="address-throttled">Too many tries. Please wait #{wait_words(wait)} and try again.</p></turbo-frame>)
      end
    end

    def self.retry_after(request)
      data = request.env["rack.attack.match_data"] || {}
      period = data[:period].to_i
      return 60 unless period.positive?

      [ period - (data[:epoch_time].to_i % period), 1 ].max
    end

    def self.wait_words(seconds) = seconds <= 90 ? "a minute" : "#{(seconds / 60.0).ceil} minutes"

    def self.json?(request)
      path = request.path.to_s
      path.start_with?("/api/") || path.end_with?(".json") || request.media_type.to_s.include?("json") ||
        request.get_header("HTTP_ACCEPT").to_s.include?("json")
    end

    def self.page
      @page ||= Rails.public_path.join("429.html").read
    rescue SystemCallError
      "Too many requests. Please wait a minute and try again.\n"
    end
  end

  self.throttled_responder = ThrottledResponse.method(:call)
end
