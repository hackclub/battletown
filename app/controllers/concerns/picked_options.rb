# Hands the choices a player picked (colour, size) to the page a refusal sends them back to, without putting them in the address. A redirect's
# address is written to the request log as "Redirected to ..." before any parameter filter sees it, and what a person ordered stays out of the
# log (config/initializers/filter_parameter_logging.rb). So the picks wait in the session, for that one page, and are cleared as it reads them.
#
# They are tied to the page they were left for (an item or an order) and only live a few minutes: a person who walks away does not find old picks
# on some other item, or on the same one the next day. Only the plain { group => option } words Shop::Options::Params accepts are ever kept,
# so what the cookie holds is a handful of short keys.
module PickedOptions
  PICKS_TTL = 5.minutes
  PICKS_SESSION_KEY = :picked_options

  private

  # `page` names where they are going ("item:tshirt", "order:12"). Nothing to carry clears whatever an earlier refusal left.
  def hand_over_picks(page, picks)
    return session.delete(PICKS_SESSION_KEY) if picks.blank?

    session[PICKS_SESSION_KEY] = { "page" => page, "picks" => picks, "at" => Time.current.to_i }
  end

  # The picks left for `page`, or {} (none, someone else's page, too old). Reading clears them either way.
  def take_picks(page)
    kept = session.delete(PICKS_SESSION_KEY)
    return {} unless kept.is_a?(Hash) && kept["page"] == page && kept["at"].is_a?(Integer) && kept["at"] > PICKS_TTL.ago.to_i

    Shop::Options.parse(kept["picks"])
  rescue Shop::OptionsMalformed
    {}
  end
end
