# Links into Telescreen, Hack Club's review workbench, the way Savepoint builds them: the player's numeric Hackatime id plus the ship's Hackatime
# projects. Nothing here calls Hackatime or Telescreen; the id comes from the stored Hackatime connection and must be all digits.
module Telescreen
  HOST = "https://telescreen.hackclub.com".freeze
  LAPSE_REVIEW = "#{HOST}/workbench/lapse".freeze
  HACKATIME_WORKBENCH = "#{HOST}/workbench/hackatime/overview".freeze

  module_function

  def hackatime_id(user)
    id = user&.hackatime_connection&.hackatime_uid.to_s
    id if id.match?(/\A\d{1,40}\z/)
  end

  # The player's Hackatime workbench with the ship's projects filtered in; the bare workbench when there is no usable id.
  def hackatime_url(user, projects = [])
    id = hackatime_id(user)
    return HACKATIME_WORKBENCH unless id

    names = Array(projects).map { |name| name.to_s.strip }.compact_blank
    query = "u=#{id}"
    query += "&p=#{names.map { |name| ERB::Util.url_encode(name) }.join(',')}" if names.any?
    "#{HACKATIME_WORKBENCH}?#{query}"
  end

  # Lapse's review workbench for the player (Savepoint's Telescreen.lapse_review_url).
  def lapse_review_url(user)
    id = hackatime_id(user)
    id ? "#{LAPSE_REVIEW}?u=#{id}" : LAPSE_REVIEW
  end
end
