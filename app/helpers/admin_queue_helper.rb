# The little avatar of the reviewer who is on a ship right now (the queue strip on a ship page): their Slack picture copy when they keep one, else
# the generated initial avatar the rest of the app uses.
module AdminQueueHelper
  def reviewer_avatar(reviewer)
    version = SlackProfile.picture_version(reviewer.id)
    url = player_avatar_path(reviewer.public_slug, v: version) if version
    profile_avatar((reviewer.display_name.presence || "?")[0].upcase, Profiles::Presenter.tone_for(reviewer.public_slug), size: :md, url: url)
  end

  # The name a player goes by (their Slack name, else their profile name), never the real name.
  def queue_username(user)
    user.slack_profile&.display_name.presence || user.profile_name.presence || "No username"
  end
end
