# What a browser reports (Intl.DateTimeFormat().resolvedOptions().timeZone, an IANA name) as the zone name the app stores, or nil. Browsers
# report names Rails has none of (America/Toronto, Asia/Calcutta): those map to a Rails zone with the same offsets all year.
module TimeZoneName
  UTC_NAMES = %w[UTC Etc/UTC GMT Etc/GMT].freeze
  IANA_LOOKING = %r{\A[A-Za-z_]+(/[A-Za-z0-9_+-]+)+\z}

  # Old names browsers still send (Chrome says Asia/Calcutta). Linux images no longer ship them (they moved to tzdata-legacy), so they are
  # translated here rather than looked up.
  RENAMED = {
    "Africa/Asmera" => "Africa/Asmara", "America/Buenos_Aires" => "America/Argentina/Buenos_Aires",
    "America/Catamarca" => "America/Argentina/Buenos_Aires", "America/Cordoba" => "America/Argentina/Buenos_Aires",
    "America/Coral_Harbour" => "America/Atikokan", "America/Godthab" => "America/Nuuk", "America/Indianapolis" => "America/Indiana/Indianapolis",
    "America/Jujuy" => "America/Argentina/Buenos_Aires", "America/Louisville" => "America/Kentucky/Louisville",
    "America/Mendoza" => "America/Argentina/Buenos_Aires", "Asia/Calcutta" => "Asia/Kolkata", "Asia/Katmandu" => "Asia/Kathmandu",
    "Asia/Rangoon" => "Asia/Yangon", "Asia/Saigon" => "Asia/Bangkok", "Asia/Ho_Chi_Minh" => "Asia/Bangkok", "Atlantic/Faeroe" => "Atlantic/Faroe", "Europe/Kiev" => "Europe/Kyiv",
    "Pacific/Enderbury" => "Pacific/Kanton", "Pacific/Ponape" => "Pacific/Pohnpei", "Pacific/Truk" => "Pacific/Chuuk"
  }.freeze

  module_function

  def from_browser(raw)
    raw = raw.to_s.strip
    raw = RENAMED.fetch(raw, raw)
    return "UTC" if UTC_NAMES.include?(raw)
    return raw if ActiveSupport::TimeZone.all.any? { |zone| zone.name == raw }
    return nil unless raw.length <= 64 && raw.match?(IANA_LOOKING)

    AddressTimeZone.rails_zone_name(raw)
  rescue TZInfo::InvalidTimezoneIdentifier
    nil
  end
end
