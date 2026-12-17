module ShipEvents
  # Staff give one person the event's sticker by hand (a case the rules miss). Writes the grant and its audit row in one transaction; granting twice is
  # refused (ShipEvents::Grant::Invalid with a message). The person is then :earned in ShipEvents::Progress and claims the usual way.
  class Grant
    class Invalid < StandardError; end

    def self.call(...) = new(...).call

    # `person` is an email address or a numeric user id, as staff type it.
    def initialize(event:, person:, by:, note: nil)
      @event = event
      @person = person.to_s.strip
      @by = by
      @note = note
    end

    def call
      user = find_user or raise Invalid, "No Battletown account matches that email or id."
      ShipEventGrant.transaction do
        grant = ShipEventGrant.new(ship_event: @event, user: user, granted_by: @by, note: @note)
        raise Invalid, grant.errors.full_messages.to_sentence unless grant.save

        AdminAudit.record!(actor: @by, action: "ship_event_granted", subject: user, metadata: { ship_event_id: @event.id, grant_id: grant.id, event_key: @event.key })
        grant
      end
    end

    private

    def find_user
      return if @person.blank?

      @person.match?(/\A\d{1,12}\z/) ? User.find_by(id: @person) : User.find_by("lower(email) = ?", @person.downcase)
    end
  end
end
