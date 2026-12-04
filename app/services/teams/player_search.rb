module Teams
  # The invite pop-up's suggestions: Battletown players whose display name or Slack name contains what was typed. Only people who could
  # actually be invited: not the person asking, onboarded, with a Slack account (the invite goes to their Slack profile), and in no crew
  # (someone in a crew cannot join another one). A person is shown the way every player sees them (PublicProfile name, Slack picture
  # from this app's own copy), nothing else, and is named by their opaque profile address, never a row number.
  module PlayerSearch
    MIN_LENGTH = 2
    MAX_LENGTH = 40
    LIMIT = 6

    Result = ::Data.define(:slug, :name, :tone, :avatar_url) do
      def initial = name.first.to_s.upcase

      def as_json(*) = { slug: slug, name: name, initial: initial, tone: tone, avatar_url: avatar_url }
    end

    module_function

    def call(viewer:, query:, limit: LIMIT)
      text = query.to_s.squish.first(MAX_LENGTH)
      return [] if text.length < MIN_LENGTH

      like = "%#{User.sanitize_sql_like(text)}%"
      users = User.where.not(id: viewer.id).where.not(onboarded_at: nil).where.not(slack_id: [ nil, "" ])
                  .where.not(id: TeamMembership.select(:user_id))
                  .left_joins(:slack_profile)
                  .where("users.profile_name ILIKE :q OR (slack_profiles.use_name AND slack_profiles.display_name ILIKE :q)", q: like)
                  .order(Arel.sql("COALESCE(users.profile_name, slack_profiles.display_name)"), :id)
                  .limit(limit).select("users.*").to_a
      profiles = SlackProfile.without_picture.where(user_id: users.map(&:id)).index_by(&:user_id)
      users.map do |user|
        row = profiles[user.id]
        version = row.picture_sha256&.first(10) if row&.use_picture
        Result.new(slug: user.public_slug, name: user.public_name(row), tone: Profiles::Presenter.tone_for(user.public_slug),
                   avatar_url: (Rails.application.routes.url_helpers.player_avatar_path(user.public_slug, v: version) if version))
      end
    end
  end
end
