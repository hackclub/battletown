# Wording for the public review queue (/queue). Wraps AdminHelper#funnel_duration so the day/hour/minute rounding exists once.
module QueueHelper
  # "under an hour", "3 hours", "1 day", "2.5 days". nil (too few ships to say) comes back as an em dash.
  def review_duration(seconds)
    return "—" if seconds.nil?
    return "under an hour" if seconds < 1.hour

    funnel_duration(Struct.new(:value, :unit).new(seconds.round, :seconds))
  end
end
