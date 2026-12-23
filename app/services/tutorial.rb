# The tutorial guard's shared rules (projects/battletown/DECISIONS.md, "Nobody ships a tutorial as it is"). A player who ships says whether the project
# is based on a tutorial, guide, jam or template (Ships::Submit, Ship, Project); if it is, they explain what they changed or added to make it their own.
module Tutorial
  URL_MAX = 300

  module_function

  # How long an explanation counts as: extra spaces and line breaks collapsed, so padding does not help.
  def own_length(text) = text.to_s.squish.length

  # The https link, tidied (lower-case host), or nil when it is not a full https link. Same rule as the demo link.
  def normalize_url(text)
    text = text.to_s
    return if text.empty? || text.length > URL_MAX || text.match?(/[[:space:][:cntrl:]]/)

    uri = URI.parse(text)
    return unless uri.is_a?(URI::HTTPS) && uri.host.present? && uri.host.include?(".") && uri.userinfo.nil?

    uri.host = uri.host.downcase
    uri.to_s
  rescue URI::InvalidURIError
    nil
  end
end
