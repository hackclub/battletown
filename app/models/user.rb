class User < ApplicationRecord
  PROJECT_KINDS = %w[game website app tool hardware undecided].freeze
  # Hardware is not supported: it stays valid for projects already saved (the allowlist above, the database check), but a new
  # pick must be one of these.
  OFFERED_PROJECT_KINDS = (PROJECT_KINDS - %w[hardware]).freeze
  DAYS = %w[monday tuesday wednesday thursday friday saturday sunday].freeze
  TIME_FORMAT = /\A([01]\d|2[0-3]):[0-5]\d\z/
  ONBOARDING_STEPS = 6 # index of the last step in OnboardingsController::STEPS
  # How long someone pledges to code on each coding day: the pace the dashboard's prize check is measured against (like Save Point's
  # daily pace). `pace_minutes` stays nil until they choose; PACE_DEFAULT is assumed meanwhile.
  PACES = [ 15, 30, 45, 60, 90, 120, 180, 240, 300 ].freeze
  PACE_DEFAULT = 60

  # Every player has a public profile: the opaque address and the name shown on it (see the concern).
  include PublicProfile
  # Staff, simulated and listed test players are never measured (analytics_excluded, refreshed on every save).
  include AnalyticsExclusion

  # Deleted by the database (ON DELETE CASCADE), so the data-deletion API removes the Hackatime tokens too.
  has_one :hackatime_connection, dependent: nil
  has_one :github_connection, dependent: nil
  has_many :commit_skips, dependent: nil

  # "I don't use GitHub" in the commit pop-up: they give a git link and press "I've committed" instead. Lasts until they connect GitHub (GithubConnection clears it on save).
  # A player who is already connected may choose it too, when their repository list or commit check gives no usable answer, so they are never stuck.
  def github_opted_out? = github_opt_out_at.present?
  has_one :hca_credential, dependent: nil # the sign-in token kept for the checkout's address lookup (see HcaCredential); the database cascades the delete
  has_one :slack_profile, dependent: nil # the Slack name and picture a player lets other players see (SlackProfiles); the database cascades the delete

  enum :verification_status, {
    needs_submission: "needs_submission",
    pending: "pending",
    verified: "verified",
    ineligible: "ineligible"
  }, default: :needs_submission, prefix: :verification

  has_many :projects, dependent: :destroy
  has_many :imported_ships, dependent: :destroy # ships from another YSWS matched by email (YswsImport)
  has_many :hackatime_links, dependent: :destroy
  has_many :ships, dependent: :destroy
  has_many :link_suggestions, through: :projects
  has_many :orders
  has_many :address_offers, dependent: nil
  # Deleted by the database (ON DELETE CASCADE).
  has_many :merch_claims, dependent: nil
  # Private staff notes about this person; deleted by the database (ON DELETE CASCADE).
  has_many :user_notes, dependent: nil
  has_many :admin_tokens, dependent: nil # staff tokens for the admin MCP server (AdminToken); the database cascades the delete

  validates :hca_uid, presence: true, uniqueness: true
  validates :email, format: { with: URI::MailTo::EMAIL_REGEXP }, length: { maximum: 254 }, allow_blank: true
  validates :display_name, length: { maximum: 100 }
  validates :first_name, :last_name, length: { maximum: 100 }
  validates :prize_key, inclusion: { in: ->(_) { Prize.keys } }, allow_nil: true
  # Every key ever offered stays valid for people who already picked it (archived items included), but a NEW pick must be an
  # item that is still on offer.
  validate :prize_still_offered, if: :prize_key_changed?
  # The choices a goal aims at (users.prize_options, { group key => option key }): each must be a choice the prize offers right now. Checked only
  # when they or the prize change, like prize_still_offered, so a choice staff archive later never blocks the person's next save (the goal just
  # stops counting it: Goal). A required group may stay unpicked: a goal is an aim, not an order.
  validate :prize_options_offered, if: -> { prize_options_changed? || prize_key_changed? }
  validate :project_kind_still_offered, if: :project_kind_changed?
  validates :project_kind, inclusion: { in: PROJECT_KINDS }, allow_nil: true
  validates :project_idea, length: { maximum: 500 }
  validates :coding_time, format: { with: TIME_FORMAT }, allow_nil: true
  validate :coding_times_are_times
  validates :time_zone, inclusion: { in: ->(_) { ActiveSupport::TimeZone.all.map(&:name) } }, allow_nil: true
  TIME_ZONE_SOURCES = %w[browser address chosen].freeze
  validates :time_zone_source, inclusion: { in: TIME_ZONE_SOURCES }, allow_nil: true
  validates :referral_source, format: { with: Referral::FORMAT }, allow_nil: true
  HEARD_ABOUT_MAX = 500
  # What brings someone to Battle Town (the onboarding question right after the prize); the key is what is stored in users.motivation.
  MOTIVATIONS = {
    "prize" => "The prize",
    "friends" => "Doing it with friends",
    "learning" => "Learning to code",
    "building" => "Building something real",
    "streak" => "A daily challenge or streak"
  }.freeze
  validates :motivation, inclusion: { in: MOTIVATIONS.keys }, allow_nil: true
  validates :heard_about, length: { maximum: HEARD_ABOUT_MAX }, allow_nil: true
  validates :coding_days, numericality: { in: 0..127, only_integer: true }
  validates :coding_experience, inclusion: { in: %w[never little few lots] }, allow_nil: true
  validates :pace_minutes, inclusion: { in: PACES }, allow_nil: true
  validates :onboarding_step, numericality: { in: 0..ONBOARDING_STEPS, only_integer: true }

  before_validation :drop_unused_coding_times
  # A new prize saved without choices (the onboarding prize step, a draft, a plain Set as goal) starts with none: the old ones were another item's.
  # "Without choices" means none were assigned in this save, not that they are unchanged: a switch to another item that sends the very picks the
  # old goal held (two items sharing a Colour group) keeps them.
  before_validation -> { self.prize_options = {} }, if: -> { prize_key_changed? && !@prize_options_assigned }
  after_save -> { @prize_options_assigned = false }
  before_save :set_signed_up_on, if: :signed_up_on_open?
  # Becoming verified / eligible releases the ships the Unified YSWS push is holding back for it (never raises, never touches the save).
  after_commit -> { UnifiedYsws::Push.eligibility_changed(self) }, if: -> { saved_change_to_verification_status? || saved_change_to_ysws_eligible? }
  # What Loops shows about them changed (the name or email from Hack Club Auth, the "no email" switch): they are due for the Loops sync (Loops::UserSync).
  after_commit :flag_loops_resync!, if: -> { saved_change_to_email? || saved_change_to_display_name? || saved_change_to_first_name? || saved_change_to_last_name? || saved_change_to_email_opted_out_at? }
  # A new daily pace is an analytics event (the onboarding choice, or a later change); it never fails the save.
  after_save -> { Analytics::Product.pace_set(self) }, if: :saved_change_to_pace_minutes?

  # Admins are the Hack Club Auth ids in the ADMIN_HCA_UIDS env var (see AdminAllowlist). Checked server-side
  # against the stored hca_uid on every call; nothing client-supplied is trusted.
  def admin? = AdminAllowlist.include?(hca_uid)

  # Two simultaneous first logins both try to INSERT; the unique index rejects one, which then retries
  # and finds the winner's row instead of surfacing a 500.
  # `draft` is what the visitor answered before signing in; it is copied onto a user who has not finished onboarding.
  def self.from_hca_claims!(claims, referral_source: nil, draft: nil)
    attempts = 0
    begin
      user = find_or_initialize_by(hca_uid: claims.fetch("sub"))
      user.referral_source = referral_source if user.new_record?
      user.apply_hca_claims(claims)
      draft&.apply_to(user) unless user.onboarded?
      user.save! # no first project here: projects start from the dashboard (Armand, 2026-11-30)
      user
    rescue ActiveRecord::RecordNotUnique
      retry if (attempts += 1) < 2
      raise
    end
  end

  # Only store what we need. phone and birthdate claims are requested but intentionally ignored (not stored,
  # not logged) pending a privacy decision. The address is used in memory to default `time_zone` (only while it
  # is blank, so a zone the user chose is never overwritten) and is otherwise dropped: only the zone is stored.
  def apply_hca_claims(claims)
    self.email = claims["email"]
    self.display_name = (claims["name"].presence || claims["nickname"].presence || display_name)&.to_s&.first(100)
    # Their real first and last name (`given_name` and `family_name`, the `profile` scope). Kept as they are on Hack Club Auth; a claim that is missing or blank
    # leaves what we have, so a sign-in whose claims are thin never erases a name.
    self.first_name = claim_name(claims["given_name"]) || first_name
    self.last_name = claim_name(claims["family_name"]) || last_name
    self.slack_id = claims["slack_id"]
    status = claims["verification_status"].to_s
    self.verification_status = status if self.class.verification_statuses.key?(status)
    self.ysws_eligible = claims["ysws_eligible"] == true
    self.verification_checked_at = Time.current
    # A stored name that is not on the list (an IANA name written before the list was enforced, say) would fail the inclusion validation and block
    # every sign-in with "Time zone is not included in the list": treat it as unset so the address default, or the schedule step, replaces it.
    return unless time_zone.blank? || !ActiveSupport::TimeZone.all.map(&:name).include?(time_zone)

    self.time_zone = AddressTimeZone.zone_name(claims)
    self.time_zone_source = ("address" if time_zone)
  end

  # Whether a detected zone may replace this one: never one chosen in Settings, nor one stored before the source was kept unless it is the
  # UTC fallback (which is what a sign-in with no usable address left behind).
  def time_zone_detectable?
    time_zone_source != "chosen" && (time_zone.blank? || time_zone == "UTC" || time_zone_source.present?)
  end

  # Saves the zone the browser reported (a stored zone name) when it may; true when the zone changed.
  def detect_time_zone(name)
    return false unless time_zone_detectable?

    changed = time_zone != name
    self.time_zone = name
    self.time_zone_source = "browser"
    save && changed
  end

  # A zone picked in Settings.
  def choose_time_zone(name)
    self.time_zone = name
    self.time_zone_source = "chosen"
  end

  # People who finished onboarding (the same test as onboarded?, as SQL so a count never loads records).
  scope :onboarded, -> { where.not(onboarded_at: nil) }

  def onboarded? = onboarded_at.present?

  # Engine DMs (Dms): the one way a person's DMs are stopped and started again. The intro DM's Unsubscribe button, the "Battletown DMs" switch in Settings
  # and the Slack button handler all call these. `dm_send` (optional) is the DM the person answered; it is stamped as the opt-out.
  def mute_dms!(dm_send = nil)
    update_columns(dm_muted_at: Time.current) unless dm_muted_at
    dm_send.update_columns(opted_out_at: Time.current) if dm_send && !dm_send.opted_out_at
  end

  def unmute_dms!
    update_columns(dm_muted_at: nil)
  end

  def dms_muted? = dm_muted_at.present?

  # "Only coin and streak alerts" (Dms::Pacing): the player chose to hear from Battletown only about coins and streaks. Set by the Settings switch and by the button
  # a tired player is offered; the decider's level is then Critical-only (Dms::Pacing::Fatigue).
  def dms_critical_only? = dm_critical_only_at.present?

  # The daily pace in minutes: the chosen one, else the default.
  def pace = pace_minutes || PACE_DEFAULT

  # The player's daily goal in minutes: their pace (onboarding's "How long can you code each day?", changed later from the dashboard's Change goal
  # pop-up or Settings), else the game's own daily goal (streaks.goal_minutes). What today's goal bar, the goal streak and Game::Settle use.
  def daily_goal_minutes(config: Game::Config.current) = pace_minutes || config.goal_minutes

  # The "no email at all" switch (Notifications::Email, behind the `email` flag): set by the settings page and by the
  # one-click unsubscribe link in every email.
  def email_opted_out? = email_opted_out_at.present?

  # They came back through Hack Club Auth (ApplicationController#sign_in). One UPDATE, no callbacks. Also due for the Loops sync, which sends the time.
  def record_sign_in!(now = Time.current) = update_columns(last_signed_in_at: now, loops_synced_at: nil)

  # Something Loops shows about this person changed (Loops::UserSync): the next run sends them first. One cheap UPDATE, no callbacks. It does not
  # check the copy in memory, which may be older than the row (a run may have sent them since it was loaded). Called from the models' commit
  # hooks, so it never raises into a save.
  def flag_loops_resync!
    self.class.where(id: id).update_all(loops_synced_at: nil) # not update_columns: a user being deleted with their projects is fine, it just finds no row
  rescue StandardError => error
    Rails.logger.warn("loops.sync flag failed (#{error.class})")
  end

  # Where this person stands on spending coins, the one place that decides it (Shop::Spendable and every note, banner
  # and staff page read it; nothing else looks at verification_status or ysws_eligible for this). One of:
  #   :ready        can spend
  #   :unverified   not verified with Hack Club yet (the verify note)
  #   :stale        verified, but the sign-in copy is older than the maximum age (asks them to sign in again)
  #   :not_eligible verified, but not eligible for Hack Club YSWS programs (never says why)
  # With the `eligibility_gate` flag OFF only the first two exist: verified spends, exactly as before the gate.
  def spend_state
    return :unverified unless verification_verified?
    return :ready unless Features.enabled?(:eligibility_gate, self)
    return :stale if verification_stale?

    ysws_eligible? ? :ready : :not_eligible
  end

  def can_spend_coins? = spend_state == :ready

  # No stored check time (never signed in since the column existed) counts as old.
  def verification_stale?
    verification_checked_at.nil? || verification_checked_at < Eligibility::Config.current.max_age.ago
  end

  # The one project hours should count toward right now (nil until they have one). Other features read this.
  def active_project = projects.find_by(active: true)

  # The player tapped Make active (or Switch back): Projects::AutoSwitch leaves their choice alone (see there), and an automatic switch
  # they have not seen yet is dropped, since they have now chosen for themselves.
  def record_active_choice!(at: Time.current)
    update_columns(active_project_chosen_at: at, active_choice_unsynced: true, auto_switched_from_project_id: nil, auto_switched_to_project_id: nil, auto_switched_at: nil)
  end

  # The automatic switch has been shown: it is said once.
  def clear_auto_switch!
    update_columns(auto_switched_from_project_id: nil, auto_switched_to_project_id: nil, auto_switched_at: nil)
  end

  def coding_day_names
    DAYS.each_with_index.filter_map { |day, index| day if coding_days.anybits?(1 << index) }
  end

  def coding_day_names=(names)
    self.coding_days = Array(names).sum { |name| (index = DAYS.index(name.to_s)) ? 1 << index : 0 }
  end

  # Different times on some days: { "monday" => "17:00" }. Only days in User::DAYS are kept and a blank time means
  # "the usual time", so it is dropped. Whether a time is a real HH:MM is left to validation (a wrong one is an error,
  # like a wrong coding_time); a day that is not selected is dropped just before validation, so assignment order
  # never matters. Takes a Hash or permitted Parameters; anything else is no overrides.
  def coding_times=(value)
    value = value.to_unsafe_h if value.respond_to?(:to_unsafe_h)
    value = {} unless value.is_a?(Hash)
    super(value.stringify_keys.slice(*DAYS).transform_values { |time| time.to_s.strip }.reject { |_, time| time.empty? })
  end

  # The time to remind on `day` ("monday"): that day's own time, else the usual coding_time (nil when neither is set).
  def coding_time_for(day) = coding_times[day.to_s].presence || coding_time

  def prize = Prize.find(prize_key)

  # Notes that this save was given choices (see the before_validation that clears them on a new prize).
  def prize_options=(value)
    @prize_options_assigned = true
    super
  end

  # The goal as the pages show it: the prize with the choices aimed at (Goal), nil without a prize. Built on each call from the per-request
  # catalogue (no query of its own), so it always follows the prize, the choices and the `shop_options` flag as they are now.
  def goal = Goal.for(prize, prize_options)

  # The goal as it is saved, so a rejected form can't change what a page shows around it (onboarding's header, the pace pop-up).
  def goal_in_database = Goal.for(Prize.find(prize_key_in_database), prize_options_in_database)

  private

  # A name claim as stored: squished, at most 100 characters, nil when blank or not text.
  def claim_name(value) = (value.is_a?(String) ? value.squish.first(100).presence : nil)

  def drop_unused_coding_times
    self.coding_times = coding_times.slice(*coding_day_names) if coding_times.keys.any? { |day| coding_day_names.exclude?(day) }
  end

  def coding_times_are_times
    errors.add(:coding_times, "must look like 17:30") unless coding_times.values.all? { |time| time.is_a?(String) && time.match?(TIME_FORMAT) }
  end

  def project_kind_still_offered
    return if project_kind.nil? || errors.include?(:project_kind)

    errors.add(:project_kind, "isn't offered any more: pick another") unless OFFERED_PROJECT_KINDS.include?(project_kind)
  end

  def prize_options_offered
    picks = Shop::Options.parse(prize_options)
    return if picks.empty?

    groups = Prize.find(prize_key)&.active_option_groups || []
    offered = picks.all? do |group_key, option_key|
      group = groups.find { |candidate| candidate.key == group_key }
      !option_key.empty? && group&.options&.any? { |option| option.key == option_key }
    end
    errors.add(:prize_options, "aren't offered on this prize any more: pick again") unless offered
  rescue Shop::OptionsMalformed
    errors.add(:prize_options, "aren't choices this prize offers")
  end

  def prize_still_offered
    return if prize_key.nil? || errors.include?(:prize_key)

    errors.add(:prize_key, "is no longer in the armoury: pick another") unless Prize.find(prize_key)&.then { |prize| prize.active? && !prize.event? }
  end

  # `signed_up_on` is the local date the account was created on, in the user's zone: the game counts hours from it
  # (Hours::Days.first_counted_date). It is set when the account is created and follows the zone only while onboarding
  # (where the zone is chosen) is unfinished; after that it is frozen, so a later zone change never moves the cutoff.
  def signed_up_on_open? = signed_up_on.nil? || (will_save_change_to_time_zone? && onboarded_at_in_database.nil?)

  def set_signed_up_on
    self.created_at ||= Time.current
    self.signed_up_on = Hours::Days.local_date(created_at, self)
  end
end
