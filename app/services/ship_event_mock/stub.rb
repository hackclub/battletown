# MOCK ONLY (branch mock/ship-event-ui). A plain Ruby stand-in for the ship event the real backend will expose, with the same methods. Built only in
# development, from ?event_ui=a|b|c (no param: nil, and the dashboard has no event markup at all), ?event_state=open|in_review|earned and ?event_popup=1.
# Never reads the database. ui, popup? and with_free_sticker? are mock switches, not part of the real shape.
module ShipEventMock
  Prize = Struct.new(:name, :picture, keyword_init: true) # picture: an existing sticker image (stand-in until the limited art arrives)
  Event = Struct.new(:name, keyword_init: true)

  class Stub
    UIS = %w[a b c d e].freeze
    STATES = %i[open in_review earned].freeze

    attr_reader :no_quests, :ui, :state, :goal_seconds, :shipped_seconds, :approved_seconds, :ends_at, :prize, :event

    def self.from_params(params)
      return unless Rails.env.development? && UIS.include?(params[:event_ui].to_s)

      new(ui: params[:event_ui].to_sym, state: params[:event_state].to_s.to_sym.presence_in(STATES) || :open,
          popup: params[:event_popup] == "1", with_free_sticker: params[:event_with_free] == "1", no_quests: params[:event_no_quests] == "1")
    end

    def initialize(ui:, state:, popup: false, with_free_sticker: false, no_quests: false, now: Time.current)
      @ui = ui
      @state = state
      @popup = popup
      @with_free_sticker = with_free_sticker
      @no_quests = no_quests # mock switch: a day with no quests (or the flag off), the event row alone
      @now = now
      @goal_seconds = 18_000
      @shipped_seconds = state == :open ? 9_000 : 18_000
      @approved_seconds = { open: 0, in_review: 9_000, earned: 18_000 }.fetch(state)
      @ends_at = (now.to_date + 3).in_time_zone.end_of_day
      @prize = Prize.new(name: "Limited-edition sticker", picture: "landing/sticker-enjoy-hack-club.svg")
      @event = Event.new(name: "Limited-edition sticker")
    end

    def popup? = @popup
    def with_free_sticker? = @with_free_sticker

    def time_left_words
      days = (ends_at.to_date - @now.to_date).to_i + 1 # today counts, so Thu to Sun is 4 days and agrees with the date shown
      "#{days} #{'day'.pluralize(days)} left"
    end

    # The words a player sees without tapping: what is going on, in plain words (days left leave out when with_days is false).
    def status_text(with_days: true)
      return "Your limited sticker is ready" if state == :earned

      core = state == :in_review ? "#{hm(shipped_seconds)} shipped, waiting for review" : progress_text
      with_days ? "#{core} · #{time_left_words}" : core
    end

    def progress_text = "#{hm(shipped_seconds)} of #{hm(goal_seconds)}"

    def progress_words = "#{hm_words(shipped_seconds)} of #{hm_words(goal_seconds)}"

    private

    def hm(seconds)
      h, m = seconds.divmod(3600).then { |hours, rest| [ hours, rest / 60 ] }
      m.zero? ? "#{h}h" : (h.zero? ? "#{m}m" : "#{h}h #{m}m")
    end

    def hm_words(seconds)
      h, rest = seconds.divmod(3600)
      m = rest / 60
      [ (pluralize_unit(h, "hour") if h.positive?), (pluralize_unit(m, "minute") if m.positive?) ].compact.join(" ")
    end

    def pluralize_unit(n, unit) = "#{n} #{unit.pluralize(n)}"
  end
end
