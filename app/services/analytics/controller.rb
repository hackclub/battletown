module Analytics
  # Included in ApplicationController. Gives every controller `track_event`, makes the first page request of a session create its visit,
  # records the day of presence for a signed-in person (the "used the platform" figure beside the daily active people, AdminMetrics), and carries the visit through sign-in (see ApplicationController#sign_in).
  #
  #   track_event(:order_placed, item_key: order.prize_key, coins: order.coins, kind: "purchase")
  #
  # The event and its properties are checked against config/analytics.yml exactly as Analytics.track does. Nothing is recorded for a bot, a prefetch,
  # a request that sends Do Not Track or Global Privacy Control, staff and simulated players, or while the kill switch is on.
  module Controller
    extend ActiveSupport::Concern

    included do
      after_action :analytics_note_navigation
    end

    private

    # `once_per_visit: true` records the event (per `step`, when it has one) at most once in this visit, so a refresh or Back does not count again.
    # `once:` is per person (a unique index on the user), which an anonymous visitor does not have yet; the visit is the anonymous visitor, so the
    # funnel's pre-sign-up events (landing and step views) check the visit instead. No new column or cookie: the visit token is the random id.
    def track_event(name, once: nil, once_per_visit: false, **props)
      return if analytics_request.ignorable?

      if once_per_visit
        return if Analytics.paused? || (current_user && Analytics.excluded?(current_user)) # nothing is recorded, so no visit is started to look in

        visit = analytics_visit
        return if visit && !visit.previously_new_record? && seen_in_visit?(name, props[:step], visit) # a visit made by this very request has no events yet

        # A double click sends two requests at once: the second would look before the first has written. One request at a time per visit
        # (a session lock, taken outside any transaction so the write lands before the lock is let go).
        return with_visit_lock(visit) do
          next if visit && !visit.previously_new_record? && seen_in_visit?(name, props[:step], visit)

          Analytics.track(name, user: current_user, visit: -> { analytics_visit }, once: once, **props)
        end
      end

      Analytics.track(name, user: current_user, visit: -> { analytics_visit }, once: once, **props)
    end

    def with_visit_lock(visit)
      return yield unless visit

      connection = AnalyticsEvent.connection
      key = connection.quote(visit.id.to_i)
      connection.execute("SELECT pg_advisory_lock(#{key})")
      begin
        yield
      ensure
        connection.execute("SELECT pg_advisory_unlock(#{key})")
      end
    end

    def seen_in_visit?(name, step, visit)
      AnalyticsEvent.where(visit_id: visit.id, name: name.to_s).where("props->>'step' IS NOT DISTINCT FROM ?", step&.to_s).exists?
    end

    def analytics_request = @analytics_request ||= RequestInfo.new(request)

    # This session's visit: found by the token, and for a page navigation started when there is none. nil for anything else without one.
    def analytics_visit
      return @analytics_visit if defined?(@analytics_visit)

      @analytics_visit = Visitor.new(session).find_or_start(analytics_request, entry_route: "#{controller_path}##{action_name}",
                                                            user: current_user, start: analytics_request.navigation?(controller_path))
    end

    # The visit this request already belongs to, found and never started (for a record that wants to say where it was written from, like an NPS
    # answer). nil when there is no live visit, for a bot, a prefetch or a Do Not Track request, while tracking is paused, and for excluded people.
    def analytics_visit_if_any
      return @analytics_visit if defined?(@analytics_visit)
      return if analytics_request.ignorable? || Analytics.paused? || (current_user && Analytics.excluded?(current_user))

      Analytics.safely("find_visit") { Visitor.new(session).find_or_start(analytics_request, entry_route: nil, user: current_user, start: false) }
    end

    # After every action: a page the person got (HTML, not an error) opens the session's visit and counts the day.
    def analytics_note_navigation
      return unless analytics_request.navigation?(controller_path) && response.status < 400 && (response.redirect? || response.media_type == "text/html")
      return if Analytics.paused? || (current_user && Analytics.excluded?(current_user))

      Analytics.safely("page_visit") do
        analytics_visit
        AnalyticsSiteDay.touch(current_user) if current_user && analytics_presence?
      end
    end

    # Whether this page counts as the person using the platform (a day of presence, which is what the "used the platform" figure reads; the headline daily active people does not). A page
    # opened from a link in a message (the NPS survey link page used to be one) opts out by overriding this: the person did not come to use Battletown.
    def analytics_presence? = true

    # The visit token (and when it was last used) the session holds now, to keep through a session reset.
    def analytics_token = Visitor.new(session).carry

    # After sign_in has reset the session and set the user: keep the visit and stamp it with the person (or drop it for staff and test players).
    def analytics_link_visit(user, previous_token)
      remove_instance_variable(:@analytics_visit) if defined?(@analytics_visit)
      Analytics.safely("link_visit") { Visitor.new(session).link!(user, previous_token) }
    end
  end
end
