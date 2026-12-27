module Nps
  # Where each NPS entry was answered and where the person came from, for /admin/nps (staff only, no names).
  #
  #   found = Nps::Origin.for(responses)   # -> { response id => Origin }, two or three queries however many entries
  #   found[response.id].answered_label    # "Orpheus prompt"
  #   found[response.id].chips             # ["Short link /slack-dm", "Slack browser", "Entry: landing"]
  #   found[response.id].guessed?          # true: no stored visit, so it is the person's latest visit shortly before they answered
  #
  # Where it was answered is the entry's `source`: `orpheus` is the Orpheus mascot on a computer, `strip` the same bubble as a strip along the
  # bottom of a phone (the screen is 40rem or narrower, see nps_orpheus_controller.js), `link` the /feedback page, and `slack_dm` the old Slack
  # link survey (removed 2026-12-02; those rows are kept).
  #
  # Where they came from is the analytics visit the answering request belonged to (NpsResponse#analytics_visit, stored by Nps::DayEntry). An
  # entry from before that column, or whose request had no visit, gets a GUESS at display time and nothing is stored: the person's newest visit
  # that started at or before `answered_at`, no more than GUESS_WINDOW earlier. A visit is one sitting (30 idle minutes end it), so a visit
  # inside the day before the answer is a sensible stand-in, and an older one would be a different trip. Slack DM answers get no guess: they
  # were given on a page that was not part of a visit.
  module Origin
    GUESS_WINDOW = 24.hours

    ANSWERED_LABELS = { "orpheus" => "Orpheus prompt", "strip" => "Phone strip", "link" => "Feedback page", "slack_dm" => "Slack DM" }.freeze
    REFERRER_LABELS = { "search" => "From search", "social" => "From social media", "hack_club" => "From a Hack Club site", "other" => "From another site" }.freeze
    IN_APP_LABELS = { "slack" => "Slack browser", "discord" => "Discord browser", "instagram" => "Instagram browser", "other_inapp" => "In-app browser" }.freeze
    DIRECT = "Direct, no tags".freeze
    UNKNOWN = "Unknown".freeze
    OLD_SLACK_LINK = "Old Slack DM link".freeze

    Found = Data.define(:source, :visit, :guessed, :short_link) do
      alias_method :guessed?, :guessed

      def answered_label = ANSWERED_LABELS.fetch(source, source.to_s.humanize)

      # The chips for where the person came from: only what is there. Empty when there is no visit.
      def chips
        return [] unless visit

        [ tags_chip, (visit.referral_slug && "Referral #{visit.referral_slug}"), REFERRER_LABELS[visit.referrer_kind],
          IN_APP_LABELS[visit.in_app], entry_chip ].compact
      end

      # The one label the tally counts this entry under: the most specific thing known about where they came from.
      def came_from
        return (source == "slack_dm" ? OLD_SLACK_LINK : UNKNOWN) unless visit
        return "Short link /#{short_link.slug}" if short_link
        return "Campaign #{visit.utm_campaign}" if visit.utm_campaign
        return "utm source #{visit.utm_source}" if visit.utm_source
        return "Referral #{visit.referral_slug}" if visit.referral_slug

        REFERRER_LABELS[visit.referrer_kind] || IN_APP_LABELS[visit.in_app] || DIRECT
      end

      private

      # A short link's three utm values name it; otherwise the utm values themselves, in one chip.
      def tags_chip
        return "Short link /#{short_link.slug}" if short_link

        tags = [ visit.utm_source, visit.utm_medium, visit.utm_campaign ].compact
        "utm #{tags.join(' / ')}" if tags.any?
      end

      def entry_chip
        page = visit.entry_route.to_s.split("#").first.to_s.tr("_/", "  ").strip
        "Entry: #{page}" if page.present?
      end
    end

    Tally = Data.define(:answered, :came_from, :guessed, :total)

    module_function

    def for(responses)
      responses = responses.to_a
      stored = AnalyticsVisit.where(id: responses.filter_map(&:analytics_visit_id)).index_by(&:id)
      guesses = guesses_for(responses.reject { |response| response.analytics_visit_id || response.source == "slack_dm" })
      links = short_links
      responses.to_h do |response|
        visit = stored[response.analytics_visit_id]
        guessed = visit.nil? && guesses.key?(response.id)
        visit ||= guesses[response.id]
        [ response.id, Found.new(source: response.source, visit: visit, guessed: guessed, short_link: visit && links[tags_of(visit)]) ]
      end
    end

    # Counts for a set of entries: how many came through each place they were answered, and each place they came from, most first.
    def tally(responses)
      found = self.for(responses).values
      Tally.new(answered: count_by(found, ANSWERED_LABELS.values) { |one| one.answered_label },
                came_from: count_by(found, []) { |one| one.came_from },
                guessed: found.count(&:guessed?), total: found.size)
    end

    # Newest visit at or before each answer, within GUESS_WINDOW, for the person who gave it. One query for all of them.
    def guesses_for(responses)
      return {} if responses.empty?

      visits = AnalyticsVisit.where(user_id: responses.map(&:user_id).uniq, started_at: (responses.map(&:answered_at).min - GUESS_WINDOW)..responses.map(&:answered_at).max)
                             .order(:started_at).group_by(&:user_id)
      responses.each_with_object({}) do |response, guesses|
        earliest = response.answered_at - GUESS_WINDOW
        visit = (visits[response.user_id] || []).reverse_each.find { |candidate| candidate.started_at <= response.answered_at && candidate.started_at >= earliest }
        guesses[response.id] = visit if visit
      end
    end
    private_class_method :guesses_for

    # Every short link, by its utm triple (inactive ones too: an old visit keeps its label). A visit tagged with all three values of a link is that link.
    def short_links
      ShortLink.all.index_by { |link| [ link.utm_source, link.utm_medium, link.utm_campaign ] }
    end
    private_class_method :short_links

    def tags_of(visit) = [ visit.utm_source, visit.utm_medium, visit.utm_campaign ]
    private_class_method :tags_of

    # Counts per label: the labels in `first` (when there are any) in that order, then the rest by count; nothing at zero.
    def count_by(found, first)
      counts = found.map { |one| yield(one) }.tally
      ordered = first.empty? ? counts.sort_by { |label, count| [ -count, label ] } : first.filter_map { |label| [ label, counts[label] ] if counts[label] }
      ordered.to_h
    end
    private_class_method :count_by
  end
end
