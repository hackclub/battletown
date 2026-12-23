module Admin
  # Staff only: simulated coded time on your OWN account, to see what players see, and the reset that takes it all back out
  # (StaffSimulation, StaffSimulation::Change). Everyone else gets the 404 of any /admin path (BaseController), and there is no :id: it is only
  # ever the signed-in staff member's own account.
  #
  # GET is the panel: a page of its own (linked from your own /admin/users/:id), or the content of the dashboard's "Staff: add time" pop-up
  # (a Turbo Frame request for "simulated_time", admin/simulated_times/_dialog). Each write redirects back to it with what happened in the
  # address (done=add-applied&minutes=15&on=2026-12-03: numbers, a date and a code from a fixed list, never free text), so inside the pop-up
  # the frame shows the result and marks the page behind as changed (modal_controller.js refreshes it when the pop-up closes). Not the flash:
  # the dashboard behind reloads itself when coded time arrives (Bosses::Live), and that page would show the flash as a toast instead.
  # Under /admin/users, so the user-management write throttle (config/initializers/rack_attack.rb, admin_users_write/ip) covers the writes.
  class SimulatedTimesController < BaseController
    # What a write can report back (`done`): the action and how it went.
    RESULTS = %w[add-applied add-duplicate fill-applied fill-nothing reset-applied reset-nothing].freeze

    def show
      @change = StaffSimulation::Change.new(staff: current_user, minutes: "", target: "project", days: "7")
      @change.date = @change.today.iso8601
      @result = result_message
      @changed = @result.present? && params[:done].to_s.end_with?("-applied")
      render_panel
    end

    def create = apply(:add!)

    def fill = apply(:fill!)

    def destroy = apply(:reset!)

    private

    def apply(action)
      @change = StaffSimulation::Change.new(staff: current_user, **change_params)
      outcome = @change.public_send(action)
      redirect_to admin_simulated_time_path(report(action, outcome)), status: :see_other
    rescue StaffSimulation::Change::Invalid
      render_panel(status: :unprocessable_content)
    end

    def render_panel(status: :ok)
      @net_seconds = StaffSimulation.net_seconds(current_user)
      @open_days = StaffSimulation.open_seconds(current_user).each_with_object(Hash.new(0)) { |((day, _), seconds), days| days[day] += seconds }.sort.reverse
      @project = current_user.active_project
      @counts_toward = @project && (@project.hackatime_links.order(:id).pick(:hackatime_project) || StaffSimulation::PROJECT_NAME)
      @tokens = %i[add fill reset].index_with { AdminUsers::Adjustment.new_token }
      render :show, status: status
    end

    # A preset button sends minutes=15 (30, 60, 120); the custom one sends minutes=custom and the number in custom_minutes.
    def change_params
      raw = params.permit(:minutes, :custom_minutes, :date, :target, :days, :token).to_h.symbolize_keys
      minutes = raw.delete(:custom_minutes)
      raw[:minutes] = minutes if raw[:minutes] == "custom"
      raw.delete(:minutes) unless raw[:minutes].nil? || raw[:minutes].match?(/\A\d{1,5}\z/)
      raw
    end

    # What happened, for the address of the redirect: a code from RESULTS, whole numbers, the date of an add.
    def report(action, outcome)
      how = { duplicate: "duplicate", applied: "applied" }.fetch(outcome.status, "nothing")
      { done: "#{action.to_s.delete_suffix('!')}-#{how}", minutes: outcome.seconds / 60, days: outcome.days,
        on: (@change.local_date&.iso8601 if action == :add!), capped: ("1" if outcome.capped) }.compact
    end

    # The sentence for the result in the address, or nil. Only codes from RESULTS, whole numbers and a date are read.
    def result_message
      done = params[:done].to_s
      return unless RESULTS.include?(done)

      minutes = params[:minutes].to_s[/\A\d{1,6}\z/].to_i
      days = params[:days].to_s[/\A\d{1,2}\z/].to_i
      on = params[:on].to_s[/\A\d{4}-\d{2}-\d{2}\z/]
      case done
      when "add-applied" then "Added #{minutes} simulated minutes#{" on #{on}" if on}.#{' Cut down to fit under the daily cap.' if params[:capped] == '1'}"
      when "add-duplicate" then "That was already added, so nothing changed."
      when "fill-applied" then "Topped up #{days} #{'day'.pluralize(days)} to the 15-minute mark (#{minutes} simulated minutes in all)."
      when "fill-nothing" then "Those days already reach the 15-minute mark, so nothing was added."
      when "reset-applied" then minutes.zero? ? "Removed the made-up #{StaffSimulation::PROJECT_NAME} link." : "Removed #{minutes} simulated minutes. Your account shows your real time again."
      when "reset-nothing" then "There is no simulated time on your account."
      end
    end
  end
end
