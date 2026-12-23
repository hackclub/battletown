module Hackatime
  # The names of the Hackatime projects a person has coded on, so every project form can offer them in a dropdown. It asks Hackatime once (GET /api/v1/authenticated/projects over the last year, or since the project
  # time cutoff when that is later, archived ones included, the same endpoint the hours source reads) and keeps only names the app can link (see HackatimeLink::NAME_FORMAT).
  # Names are the person's own and are never logged or cached.
  #
  #   result = Hackatime::ProjectNames.for(user)
  #   result.ok?    # false: no connection, it needs reconnecting, or Hackatime did not answer: the page shows the dropdown switched off, with the reason
  #   result.reason # nil when ok; :not_connected (no connection, or it needs reconnecting) or :unavailable (Hackatime did not answer)
  #   result.names  # sorted, de-duplicated, without any name this person has already linked
  #   result.left_out_linked? # whether a name Hackatime offered was left out only because it is linked to another of their projects
  #
  # `project:` keeps the names linked to THAT project in the list (a form that edits the project shows them ticked); names linked to any
  # other of their projects stay out. `timeout:` (seconds) shortens the open and read timeouts, for pages a person is waiting on.
  class ProjectNames
    Result = Data.define(:ok, :names, :reason, :seconds, :last_heartbeat, :left_out_linked) do
      def initialize(ok:, names:, reason: nil, seconds: {}, last_heartbeat: {}, left_out_linked: false) = super
      def ok? = ok

      # True when Hackatime offered at least one name that was left out of `names` because it is linked to another of this person's projects.
      def left_out_linked? = left_out_linked

      # The names coded on most recently first (the likely project on top), by Hackatime's most_recent_heartbeat. Ties go to the most coding time,
      # then the alphabetical order of `names`; names with no heartbeat time go last. With no times at all (Hackatime sent names only) this is `names` unchanged.
      def recent_names
        names.each_with_index.sort_by { |name, index| [ last_heartbeat.key?(name) ? 0 : 1, -last_heartbeat.fetch(name, 0), -seconds.fetch(name, 0), index ] }.map(&:first)
      end
    end

    LOOKBACK_DAYS = 365
    RECENT_DAYS = 7
    MAX_NAMES = 500

    def self.for(user, project: nil, timeout: nil, client_factory: nil)
      client_factory ||= timeout ? ->(connection) { Client.new(connection, open_timeout: timeout, read_timeout: timeout, max_retries: 0) } : ->(connection) { Client.new(connection) }
      new(user, client_factory, project).result
    end

    def initialize(user, client_factory, project = nil)
      @user = user
      @client_factory = client_factory
      @project = project
    end

    def result
      connection = @user.hackatime_connection
      return failed(:not_connected) if connection.nil? || connection.needs_reconnect?

      return dev_result if Rails.env.development? && connection.access_token == Hca::DevFake::HACKATIME_TOKEN

      body = @client_factory.call(connection).get_json("/api/v1/authenticated/projects", start_date: window_start.iso8601(3),
                                                       end_date: Time.current.iso8601(3), include_archived: "true")
      projects = Array(body["projects"])
      names, left_out = usable(projects)
      Result.new(ok: true, names: names, seconds: seconds_for(projects, names), last_heartbeat: last_heartbeat_for(projects, names), left_out_linked: left_out)
    rescue Client::AuthError
      failed(:not_connected)
    rescue Client::Error
      failed(:unavailable)
    end

    private

    # Development only, for the fake Hackatime link a dev login gets (Hca::DevFake): there is no Hackatime to ask, so the names are the Hackatime
    # projects on the player's own ledger entries (the dev time page and the demo seed write them).
    def dev_result
      rows = HourEntry.where(user_id: @user.id).where.not(hackatime_project: nil).group(:hackatime_project).sum(:seconds)
      projects = rows.map { |name, seconds| { "name" => name, "total_seconds" => seconds } }
      names, left_out = usable(projects)
      Result.new(ok: true, names: names, seconds: seconds_for(projects, names), left_out_linked: left_out)
    end

    # Hackatime's total_seconds for each kept name (the biggest when a name repeats); a project it gave no number for has none.
    def seconds_for(projects, names)
      kept = names.to_set
      projects.each_with_object({}) do |project, seconds|
        next unless project.is_a?(Hash) && project["total_seconds"].is_a?(Numeric)
        name = project["name"].to_s.strip
        seconds[name] = [ seconds[name].to_i, project["total_seconds"].to_i ].max if kept.include?(name)
      end
    end

    # Hackatime's most_recent_heartbeat for each kept name as epoch seconds (the newest when a name repeats); a project it gave no readable time for has none.
    def last_heartbeat_for(projects, names)
      kept = names.to_set
      projects.each_with_object({}) do |project, latest|
        next unless project.is_a?(Hash)
        name = project["name"].to_s.strip
        next unless kept.include?(name)
        at = heartbeat_time(project["most_recent_heartbeat"])
        latest[name] = [ latest[name], at ].compact.max if at
      end
    end

    def heartbeat_time(value)
      case value
      when Numeric then value.to_f
      when String then Time.iso8601(value).to_f
      end
    rescue ArgumentError
      nil
    end

    def failed(reason) = Result.new(ok: false, names: [], reason: reason)

    # The last year, but never before the project time cutoff (ships.project_time_from), and always at least the last RECENT_DAYS: a project
    # coded on this week is offered even when that time is from before the cutoff or before they signed up, so the list is not empty for someone who
    # already codes. Offering a name credits nothing: what counts toward a ship, a bar or coins starts at Ships::Window.first_date (the later of
    # their first counted day and the cutoff), whatever this list showed.
    def window_start
      zone = ActiveSupport::TimeZone[@user.time_zone.to_s] || ActiveSupport::TimeZone["UTC"]
      today = zone.now.beginning_of_day
      cutoff = Ships::Config.current.project_time_from
      floor = [ today - LOOKBACK_DAYS.days, (zone.local(cutoff.year, cutoff.month, cutoff.day) if cutoff) ].compact.max
      [ floor, today - RECENT_DAYS.days ].min
    end

    # [the names to offer, whether a name that would otherwise be offered was left out because it is linked to another of their projects].
    def usable(projects)
      taken = HackatimeLink.where(user_id: @user.id)
      taken = taken.where.not(project_id: @project.id) if @project&.persisted?
      linked = taken.pluck(:hackatime_project).to_set
      names = projects.filter_map { |project| project["name"].to_s.strip if project.is_a?(Hash) }
      linkable = names.uniq.select { |name| name.length <= HackatimeLink::NAME_MAX && name.match?(HackatimeLink::NAME_FORMAT) }
      offered = linkable.reject { |name| linked.include?(name) }.sort_by { |name| [ name.downcase, name ] }.first(MAX_NAMES)
      [ offered, linkable.any? { |name| linked.include?(name) } ]
    end
  end
end
