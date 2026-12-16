module Admin
  # /admin/crescent, /admin/terra: staff find someone's ships in that program by the email they used there and attach them to a Battletown account by hand
  # (for people whose email there is not their Hack Club one). Attaching writes the ships to that account (YswsImport::Importer) and an audit row first (ids and
  # counts, never the email). It reads the local copy of the program's ships (YswsShip) and shows how many it holds and when it was last synced from
  # Airtable, or the last error; "Sync now" queues a sync in the background (YswsImport::Sync). Read-only against Airtable.
  class YswsImportsController < BaseController
    before_action :set_program
    before_action :require_participant_program, only: :participants

    helper_method :program, :admin_imports_path, :sync_admin_imports_path, :participants_admin_imports_path, :participants?

    def show
      @status = lookup_status
      @sync_status = sync_status
      @query = params[:q].to_s.strip.downcase.presence
      load_participants_panel if participants?
      return unless @query

      @ships = lookup { YswsImport.source.ships_for(@query, program: program) }
      @held_by = ImportedShip.where(ysws: program.key, record_id: @ships.map(&:record_id)).index_by(&:record_id) if @ships
    end

    def sync
      YswsSyncJob.perform_later(program.key)
      redirect_to admin_imports_path, notice: "Sync started. It runs in the background; reload in a minute to see the result.", status: :see_other
    end

    # Terra only. Loads the pasted list ("Add to list" never removes; "Replace list" makes the list exactly the paste). The audit row holds counts only, never an
    # email. People on the list who are already past the milestone are paid by a scan queued right away (and by the cron run after it).
    def participants
      mode = params[:mode] == "replace" ? :replace : :add
      result = YswsParticipant.transaction do
        YswsImport::ParticipantList.load(program.key, params[:list_emails], mode: mode).tap do |loaded|
          next if loaded.error

          AdminAudit.record!(actor: current_user, action: "ysws_participants_loaded", subject: current_user,
                             metadata: { program: program.key, mode: mode.to_s, added: loaded.added, existing: loaded.existing, skipped: loaded.skipped, removed: loaded.removed })
        end
      end
      return redirect_to(admin_imports_path, alert: result.error, status: :see_other) if result.error

      YswsMilestoneScanJob.perform_later
      redirect_to admin_imports_path, notice: participants_notice(result, mode), status: :see_other
    end

    def create
      query = params[:q].to_s.strip.downcase
      target = find_user(params[:account])
      return redirect_to(admin_imports_path(q: query), alert: "No Battletown account matches that email or id.", status: :see_other) unless target

      ships = lookup { YswsImport.source.ships_for(query, program: program) }
      return redirect_to(admin_imports_path(q: query), alert: "The lookup failed, so nothing was attached.", status: :see_other) if ships.nil?
      return redirect_to(admin_imports_path(q: query), alert: "No ships found for that email.", status: :see_other) if ships.empty?

      result = ImportedShip.transaction do
        AdminAudit.record!(actor: current_user, action: "ysws_ships_attached", subject: target, metadata: { program: program.key, ships: ships.size })
        YswsImport::Importer.attach!(user: target, program: program, ships: ships)
      end
      redirect_to admin_imports_path(q: query), notice: attached_notice(result, target), status: :see_other
    end

    private

    def set_program = @program = YswsImport::Program.find(params[:program]) or raise ActionController::RoutingError, "Not Found"

    def program = @program

    def participants? = YswsImport::PARTICIPANT_PROGRAMS.include?(program.key)

    def require_participant_program
      raise ActionController::RoutingError, "Not Found" unless participants?
    end

    def participants_admin_imports_path = public_send("participants_admin_#{program.key}_imports_path")

    # The count on the list, whether one email is on it (never the list itself), and how many milestone bonuses are paid.
    def load_participants_panel
      @participants_count = YswsImport::ParticipantList.count(program.key)
      @milestone_paid = YswsImport::Milestone.paid_count
      @bonus_on = Features.enabled?(:terra_bonus)
      @check = params[:check_email].to_s.strip.downcase.presence
      @listed = YswsParticipant.listed?(program.key, @check) if @check
    end

    def participants_notice(result, mode)
      parts = [ "Added #{result.added}", "already there #{result.existing}", "skipped #{result.skipped} invalid" ]
      parts << "removed #{result.removed}" if mode == :replace
      "#{parts.join(', ')}."
    end

    # This program's own page and its sync button's path (/admin/crescent, /admin/terra).
    def admin_imports_path(*args, **options) = public_send("admin_#{program.key}_imports_path", *args, **options)

    def sync_admin_imports_path = public_send("sync_admin_#{program.key}_imports_path")

    def find_user(text)
      text = text.to_s.strip
      return if text.blank?

      text.match?(/\A\d{1,12}\z/) ? User.find_by(id: text) : User.find_by("lower(email) = ?", text.downcase)
    end

    # nil when the lookup failed.
    def lookup
      yield
    rescue StandardError => error
      Rails.logger.warn("Admin #{program.ysws_name} lookup failed: #{error.class.name}")
      nil
    end

    # The status line: "Crescent lookup: OK, 290 ships", or what went wrong; then when the copy was last synced from Airtable, or the last error.
    def lookup_status
      rows, with_email = YswsImport.source.status(program: program)
      return "#{program.ysws_name} lookup: failed (ships came back without an email field, so no one can be matched)" if rows.positive? && with_email.zero?

      "#{program.ysws_name} lookup: OK, #{rows} #{'ship'.pluralize(rows)}#{' (fake data)' if YswsImport.source.is_a?(YswsImport::Fake)}"
    rescue StandardError => error
      "#{program.ysws_name} lookup: failed (#{error.respond_to?(:code) ? error.code : error.class.name})"
    end

    def sync_status
      run = YswsImport::Sync.last_run(program)
      return "Never synced from Airtable yet." unless run

      synced = run[:last_ok_at] ? "Last synced #{run[:last_ok_at].utc.strftime('%-d %b %Y %H:%M')} UTC." : "Never synced successfully."
      run[:ok] ? synced : "#{synced} Last attempt failed: #{run[:reason].presence || run[:error]} at #{run[:at].utc.strftime('%-d %b %Y %H:%M')} UTC; the older copy is still in use."
    end

    def attached_notice(result, target)
      parts = [ "#{result.created} #{'ship'.pluralize(result.created)} attached" ]
      parts << "#{result.existing} already theirs" if result.existing.positive?
      parts << "#{result.taken} held by another account" if result.taken.positive?
      parts << "#{result.left_out} left out (the limit is #{Project::MAX_PER_USER} projects)" if result.left_out.positive?
      note = target.onboarded? ? " They have finished onboarding, so these are added as inactive projects they can switch to." : ""
      "#{parts.to_sentence}.#{note}"
    end
  end
end
