# Enforced CSP. Scripts and styles are nonce-based (importmap/Turbo use the nonce automatically),
# so inline <script>/<style> blocks need `nonce: true` and style="" attributes are not allowed.
# form-action includes the Hack Club Auth host because browsers enforce it on redirects after a form POST.
# ws:// or wss:// plus the host of APP_URL (nil when there is none, e.g. the asset build).
cable_origin = begin
  uri = URI(ENV["APP_URL"].to_s)
  "#{uri.scheme == 'https' ? 'wss' : 'ws'}://#{uri.host}#{":#{uri.port}" unless uri.port == uri.default_port}" if uri.host
rescue URI::InvalidURIError
  nil
end

# Autoloading is not ready while initializers run, so load the one file that holds the Jams address.
require Rails.root.join("app/services/jams").to_s

Rails.application.configure do
  config.content_security_policy do |policy|
    policy.default_src :self
    policy.script_src :self
    policy.style_src :self
    policy.img_src :self, :data, :blob, :https # a README's pictures on the review page, and blob: for the ship form's local screenshot preview (they live on GitHub's hosts or anywhere the README points)
    policy.font_src :self
    policy.media_src :self, :https # a timelapse's video file from Lapse (the review page plays them inline; the host is Lapse's storage)
    # The live boss stage's websocket (/cable, same origin). `'self'` covers it in current browsers; older Safari needs the ws(s) origin
    # spelled out, so it is, from the app's own address.
    # The page asks Hack Club Auth who is visiting (see config.x.hca.whoami_enabled); only then may it reach the issuer. Also the live boss stage's websocket (/cable, same origin; older Safari needs the ws(s) origin spelled out).
    policy.connect_src(*[ :self, *Array(cable_origin), (URI(Rails.configuration.x.hca.whoami_url).then { |u| "#{u.scheme}://#{u.host}#{":#{u.port}" unless u.port == u.default_port}" } if Rails.configuration.x.hca.whoami_enabled && Rails.configuration.x.hca.whoami_url.start_with?("http")) ].compact)
    policy.object_src :none
    policy.base_uri :self
    policy.frame_ancestors :none
    # Chrome also checks redirects after a form POST against form-action: the "Connect" buttons POST to this app,
    # which redirects to Hack Club Auth or Hackatime, and "Yes, guide me" POSTs to /dashboard/guide, which redirects to Hack Club Jams, so all three origins must be listed (and GitHub's, which "Connect GitHub" on the commit pop-up redirects to).
    policy.form_action :self, Rails.configuration.x.hca.issuer, Rails.configuration.x.hackatime.base_url, Jams::URL, "https://github.com"
  end

  config.content_security_policy_nonce_generator = ->(_request) { SecureRandom.base64(16) }
  config.content_security_policy_nonce_directives = %w[script-src style-src]
end
