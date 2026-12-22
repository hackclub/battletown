# Wording for the public review queue (/queue). Whole numbers only, the way Stardance's queue page words it:
# hours up to two days ("44 hours"), whole days after that ("3 days").
module QueueHelper
  # nil (too few ships to say) comes back as an em dash.
  def review_duration(seconds)
    return "—" if seconds.nil?
    return "under an hour" if seconds < 1.hour
    return pluralize((seconds / 3600.0).round, "hour") if seconds < 2.days

    pluralize((seconds / 86_400.0).round, "day")
  end
end
