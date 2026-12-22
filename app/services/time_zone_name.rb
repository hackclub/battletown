# What a browser reports (Intl.DateTimeFormat().resolvedOptions().timeZone, an IANA name) as the zone name the app stores, or nil. Browsers
# report names Rails has none of (America/Toronto, Asia/Calcutta): those map to a Rails zone with the same offsets all year.
module TimeZoneName
  UTC_NAMES = %w[UTC Etc/UTC GMT Etc/GMT].freeze
  IANA_LOOKING = %r{\A[A-Za-z_]+(/[A-Za-z0-9_+-]+)+\z}

  module_function

  def from_browser(raw)
    raw = raw.to_s.strip
    return "UTC" if UTC_NAMES.include?(raw)
    return raw if ActiveSupport::TimeZone.all.any? { |zone| zone.name == raw }
    return nil unless raw.length <= 64 && raw.match?(IANA_LOOKING)

    AddressTimeZone.rails_zone_name(raw)
  rescue TZInfo::InvalidTimezoneIdentifier
    nil
  end
end
