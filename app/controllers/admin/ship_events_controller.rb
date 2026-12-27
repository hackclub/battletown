module Admin
  # /admin/ship_event: staff write the ship event (the window, the goal and the prize), see how many people are where, and give the sticker to one person
  # by hand. Works whether or not the `ship_event` flag is on (the flag only decides what players see). One event runs at a time (ShipEvent validates it):
  # the page edits the newest event and offers a new one beside it. Times are typed and shown in Eastern time (AdminClock, the staff pages' clock) and stored as instants. Every change writes an audit row in the same transaction.
  class ShipEventsController < BaseController
    def show
      @event = ShipEvent.newest_first.first
      @new_event = blank_event
      load_page
    end

    def create
      @event = ShipEvent.new(attributes.merge(key: params.dig(:ship_event, :key).to_s))
      save_event(@event, created: true)
    end

    def update
      @event = ShipEvent.find_by!(key: params.dig(:ship_event, :key).to_s)
      @event.assign_attributes(attributes)
      save_event(@event, created: false)
    end

    def grants
      event = ShipEvent.find_by!(key: params[:event_key].to_s)
      grant = ShipEvents::Grant.call(event: event, person: params[:person], by: current_user, note: params[:note])
      redirect_to admin_ship_event_path, notice: "Granted. #{grant.user.display_name.presence || "They"} can now claim the sticker.", status: :see_other
    rescue ShipEvents::Grant::Invalid => error
      redirect_to admin_ship_event_path, alert: error.message, status: :see_other
    end

    private

    def save_event(event, created:)
      saved = ShipEvent.transaction do
        next false unless event.save

        AdminAudit.record!(actor: current_user, action: "ship_event_saved", subject: current_user,
                           metadata: { ship_event_id: event.id, event_key: event.key, created: created, goal_seconds: event.goal_seconds })
        true
      end
      return redirect_to(admin_ship_event_path, notice: created ? "Event started." : "Event saved.", status: :see_other) if saved

      if created
        @new_event = event
        @event = ShipEvent.newest_first.first
      else
        @new_event = blank_event
      end
      load_page
      render :show, status: :unprocessable_content
    end

    def load_page
      @prizes = Prize.event_prizes
      @standings = ShipEvents::Standings.for(@event) if @event&.persisted?
      @flag_on = Features.enabled?(:ship_event)
    end

    # The form's fields. Times are typed in Eastern time (a datetime-local field has no zone; AdminClock.zone, so EST or EDT as the date says); the goal is typed in hours and kept in seconds.
    def attributes
      fields = params.expect(ship_event: %i[name starts_at ends_at goal_hours prize_key])
      { name: fields[:name], starts_at: eastern(fields[:starts_at]), ends_at: eastern(fields[:ends_at]), prize_key: fields[:prize_key],
        goal_seconds: hours_to_seconds(fields[:goal_hours]) }
    end

    # A wall-clock time in the staff zone, as an instant. The date decides EST or EDT: a time that does not exist on the spring change moves an hour
    # on, and one that happens twice on the autumn change is the first (EDT) one.
    def eastern(text) = (AdminClock.zone.parse(text.to_s) if text.to_s.strip.present?)

    def hours_to_seconds(text)
      hours = Float(text.to_s.strip, exception: false)
      (hours * 3600).round if hours
    end

    # The new-event form starts when the newest event ends (or the next Eastern hour, if that is later), so saving it as it stands does not overlap the one
    # that is running, and runs a week of calendar days in Eastern time, so a daylight saving change does not make it an hour short or long.
    def blank_event
      start = [ next_hour, ShipEvent.newest_first.first&.ends_at&.in_time_zone(AdminClock.zone) ].compact.max
      ShipEvent.new(starts_at: start, ends_at: start + 7.days, goal_seconds: ShipEvent::DEFAULT_GOAL_SECONDS, prize_key: default_prize_key)
    end

    def next_hour = Time.current.in_time_zone(AdminClock.zone).beginning_of_hour + 1.hour

    def default_prize_key = Prize.event_prizes.first&.key
  end
end
