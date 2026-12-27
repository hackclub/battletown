require "ipaddr"
require "uri"

module ImageStore
  # The R2 settings, read from the environment in one place and validated (the owner sets them on Orchard; they are never in a file, a log line,
  # an error or the admin page).
  #
  #   R2_ACCOUNT_ID         32 hex characters; the endpoint is https://<account>.r2.cloudflarestorage.com (not needed when R2_ENDPOINT is set)
  #   R2_BUCKET             the one private bucket
  #   R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY    an R2 API token scoped to that bucket ("Object Read & Write")
  #   R2_ENDPOINT           optional full override (an https URL, e.g. the EU jurisdiction endpoint); plain http only for a loopback host in
  #                         development and test (the local stub server)
  #   R2_PREFIX             optional, [a-z0-9][a-z0-9_-]{0,38}: prepended inside the client, never stored in the database. Never change it once data exists
  #
  # `configured?` is true when nothing is missing or wrong, and `problems` then lists the NAMES of what is (never a value). In the test
  # environment only an explicit loopback R2_ENDPOINT counts, so a real credential in a developer's .env can never reach a test run.
  #
  # `ImageStore::Config.current` is memoized per environment (it follows a changed ENV by itself). `current.with(read_timeout: 0.3)` builds a variant
  # and `Config.override(read_timeout: 0.3)` lays one over the environment for a test; `reset!` clears both.
  class Config < Data.define(:account_id, :bucket, :access_key_id, :secret_access_key, :endpoint_override, :prefix_setting, :rails_env,
                             :connect_timeout, :read_timeout)
    ENV_NAMES = %w[R2_ACCOUNT_ID R2_BUCKET R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY R2_ENDPOINT R2_PREFIX].freeze
    ACCOUNT_ID = /\A\h{32}\z/
    BUCKET = /\A[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]\z/
    PREFIX = /\A[a-z0-9][a-z0-9_-]{0,38}\z/
    # Whitespace and control characters in a credential are a paste mistake (a newline from a dashboard), and would break the signature.
    CREDENTIAL = /\A[\x21-\x7E]{1,256}\z/
    IPV6_GLOBAL = IPAddr.new("2000::/3")
    IPV6_TUNNELS = %w[2002::/16 2001::/32 2001:db8::/32].map { |range| IPAddr.new(range) }.freeze
    # ".svc" and ".cluster.local" are the pod network's own DNS (kubernetes.default.svc, a database service).
    INTERNAL_SUFFIXES = %w[.localhost .local .internal .localdomain .lan .home.arpa .svc .cluster .cluster.local].freeze
    CONNECT_TIMEOUT = 5
    READ_TIMEOUT = 15

    class << self
      def current
        fingerprint = ENV.values_at(*ENV_NAMES) << Rails.env.to_s << @overrides
        return @current if @current && @fingerprint == fingerprint

        @fingerprint = fingerprint
        @current = from_env(ENV, rails_env: Rails.env.to_s).with(**(@overrides || {}))
      end

      # Test seam: settings (e.g. read_timeout: 0.3) laid over whatever the environment says, until `reset!`.
      def override(**settings)
        @overrides = settings.freeze
        @current = nil
      end

      def reset!
        @current = @overrides = @fingerprint = nil
      end

      def from_env(env = ENV, rails_env: Rails.env.to_s)
        new(account_id: clean(env["R2_ACCOUNT_ID"]), bucket: clean(env["R2_BUCKET"]), access_key_id: clean(env["R2_ACCESS_KEY_ID"]),
            secret_access_key: clean(env["R2_SECRET_ACCESS_KEY"]), endpoint_override: clean(env["R2_ENDPOINT"]), prefix_setting: clean(env["R2_PREFIX"]),
            rails_env: rails_env, connect_timeout: CONNECT_TIMEOUT, read_timeout: READ_TIMEOUT)
      end

      private

      def clean(value) = value.to_s.strip.presence
    end

    def configured? = problems.empty?

    # Names of the missing or invalid settings, e.g. ["R2_BUCKET", "R2_ENDPOINT:insecure"]. Never a value.
    def problems
      list = []
      list << "R2_BUCKET" unless bucket&.match?(BUCKET)
      list << "R2_ACCESS_KEY_ID" unless access_key_id&.match?(CREDENTIAL)
      list << "R2_SECRET_ACCESS_KEY" unless secret_access_key&.match?(CREDENTIAL)
      list << "R2_PREFIX" if prefix_setting && !prefix_setting.match?(PREFIX)
      list.concat(endpoint_problems)
      list
    end

    # The S3 endpoint, or nil when it cannot be worked out (see `problems`).
    def endpoint
      return nil if endpoint_problems.any?

      override_uri ? override_uri.to_s.chomp("/") : "https://#{account_id}.r2.cloudflarestorage.com"
    end

    # What the admin page may say about it, never the host: "cloudflare" (the account endpoint), "custom" (an https override) or "local" (loopback).
    def endpoint_kind
      return :unknown if endpoint.nil?

      if override_uri.nil? then :cloudflare
      elsif loopback?(override_uri.host) then :local
      else :custom
      end
    end

    # The key prefix inside the bucket ("" or "name/").
    def prefix = prefix_setting&.match?(PREFIX) ? "#{prefix_setting}/" : ""

    # Never prints a setting: this object ends up in exception messages, logs and test failures.
    def inspect = "#<ImageStore::Config configured=#{configured? ? 'yes' : 'no'}>"
    alias_method :to_s, :inspect

    # `pp`, `as_json` and `to_json` would otherwise print every field.
    def pretty_print(printer) = printer.text(inspect)
    def as_json(*) = { "configured" => configured? }

    private

    # (Not memoized: a Data object is frozen. These are a few string checks.)
    def endpoint_problems
      if endpoint_override.nil?
        return [ "R2_ENDPOINT" ] if rails_env == "test" # a test never derives an endpoint from an account id: only an explicit loopback stub counts
        return account_id&.match?(ACCOUNT_ID) ? [] : [ "R2_ACCOUNT_ID" ]
      end

      uri = override_uri
      return [ "R2_ENDPOINT:invalid" ] if uri.nil?

      loopback = loopback?(uri.host)
      return [ "R2_ENDPOINT:not_loopback_in_test" ] if rails_env == "test" && !loopback
      local_env = %w[test development].include?(rails_env)
      return [ "R2_ENDPOINT:insecure" ] if uri.scheme == "http" && !(loopback && local_env)
      # Anywhere else the override must be a public DNS name (an EU jurisdiction endpoint, say): never this machine, the pod network or the cloud
      # metadata service, so a wrong or hostile variable cannot turn the image client into a request forger.
      return [ "R2_ENDPOINT:internal" ] if !local_env && internal_host?(uri.host)

      []
    end

    # The override as a URI when it is a plain origin (http or https, a host, no userinfo, path, query or fragment), else nil.
    def override_uri
      return nil if endpoint_override.nil?

      uri = URI.parse(endpoint_override)
      ok = %w[http https].include?(uri.scheme) && uri.host.present? && uri.userinfo.nil? && uri.query.nil? && uri.fragment.nil? && [ "", "/" ].include?(uri.path)
      ok ? uri : nil
    rescue URI::InvalidURIError
      nil
    end

    # Not a public DNS name: a loopback, private, link-local or unspecified address, "localhost", a single-label or cluster-internal name, or
    # anything that is not a plain name or a plain IP (a decimal or hex IP such as 2130706433 or 0x7f.1 resolves to an address without looking like one).
    def internal_host?(host)
      host = host.to_s.downcase.delete_prefix("[").delete_suffix("]").chomp(".")
      address = begin
        IPAddr.new(host)
      rescue IPAddr::Error
        nil
      end
      if address&.ipv6?
        # Only global unicast (2000::/3) can be public. That alone drops loopback, unique-local, link-local, site-local, IPv4-mapped (::ffff:0.0.0.0)
        # and NAT64 (64:ff9b::/96, an IPv4 address in disguise). 6to4 and Teredo sit inside 2000::/3 but carry an IPv4 address as well (2002:a9fe:a9fe:: is
        # the metadata service), and documentation space is never real.
        !IPV6_GLOBAL.include?(address) || IPV6_TUNNELS.any? { |range| range.include?(address) }
      elsif address
        address.loopback? || address.private? || address.link_local? || address.to_i.zero? || IPAddr.new("100.64.0.0/10").include?(address)
      else
        host.end_with?(*INTERNAL_SUFFIXES) || !host.match?(/\A([a-z0-9-]+\.)+[a-z][a-z0-9-]*\z/)
      end
    end

    def loopback?(host)
      host = host.to_s.delete_prefix("[").delete_suffix("]")
      host == "localhost" || IPAddr.new(host).loopback?
    rescue IPAddr::InvalidAddressError
      false
    end
  end
end
