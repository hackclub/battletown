# A teen's request to turn the time coded on one project (since their last ship) into approved hours and coins.
#
# The window is snapshotted when the ship is saved: `coded_seconds`, the local dates it covers and the seconds per
# date (`daily_seconds`, { "2026-11-09" => 3600 }) and the Hackatime project names it covers (`hackatime_projects`),
# so hours coded afterwards belong to the next ship, approval never depends on the live ledger, and moving a link to
# another project cannot ship the same hours again (Ships::Window). Status: draft (editable), submitted (waiting for staff), approved (with
# `approved_seconds` <= coded), changes_needed (the reviewer's notes, as to-dos in `review_todos` or free text in `rejection_reason`; the window is
# free again, so it can be fixed and shipped as a new ship), rejected (with a reason; the project cannot be shipped again and the hours stay
# spent) or withdrawn. Ships rejected before the two were split stay `rejected`, so they block their project too. Coins are never stored here: approval writes Coins::Ledger rows that reference the ship.
#
# A ship is stamped with the boss it hits (`boss_id`) and the damage multiplier it gets (`damage_multiplier_milli`, 1000 is x1) at the
# moment it is submitted, in the same transaction that checks whether the boss fell (Bosses::Assign), and both are frozen from then on.
# A draft has neither. Old ships have the multiplier 1000, and ones from before the chain may have no boss (they still count in all-time hours).
# The ship keeps its boss when it is withdrawn or rejected, for history, but stops counting for it; fixing and shipping again is a NEW ship
# that hits whichever boss is live then. One coded hour never hits two bosses, though: a ship whose boss has been defeated cannot be withdrawn
# (Ships::Withdraw::BossDefeated), and one rejected after the defeat keeps its hours spent (`hours_spent`, Ships::Reject): they cannot be shipped again.
#
# Deleted with the user and with the project by the database (ON DELETE CASCADE). `reviewer_id` is a staff user and
# is nulled when that user is deleted. Transitions live in Ships::Submit, Ships::Approve, Ships::Reject and
# Ships::Withdraw (each locks the ship or the project row); the unique index allows one draft per project; waiting ships are not limited.
class Ship < ApplicationRecord
  STATUSES = %w[draft submitted approved rejected changes_needed withdrawn].freeze
  OPEN_STATUSES = %w[draft submitted].freeze
  # The statuses of a decision about a ship that was sent, or a ship still waiting (a draft or a withdrawn ship is neither): what Project#decision_ship reads.
  DECISION_STATUSES = %w[submitted approved rejected changes_needed].freeze
  # The statuses a reviewer sends a ship back with: both carry the reviewer's words in `rejection_reason`.
  SENT_BACK_STATUSES = %w[rejected changes_needed].freeze
  # The statuses whose window is spoken for (a changes-needed or withdrawn ship gives its window back, except a changes-needed one with `hours_spent`:
  # see `window_taken`). These are also the statuses that deal damage to a boss.
  WINDOW_STATUSES = %w[submitted approved].freeze
  DESCRIPTION_MAX = 1000
  URL_MAX = 300
  REASON_MAX = 1000
  # The reviewer's to-do list for a ship sent back for changes (one line each, joined into `rejection_reason`): room for every check a review can fail.
  CHANGES_MAX = 4000
  NOTE_MAX = 300
  # What a reviewer may tell the player when approving (`approval_message`); the review page and the database check the same limit.
  APPROVAL_MESSAGE_MAX = 700
  # What leads the message wherever the player reads it (Slack, email, the ship page).
  APPROVAL_MESSAGE_LEAD_IN = "A reviewer said:".freeze
  MADE_IT_OWN_MAX = 1000 # the explanation that goes with "based on a tutorial"; the database checks the same limit
  # The damage multiplier in thousandths (1000 is x1): the biggest base a boss can have times the biggest bonus game.yml accepts, so no
  # setting an admin may save can make a submit fail. The database checks the same range.
  MULTIPLIER_MILLI_RANGE = 1..(Boss::HP_PER_HOUR_MILLI_RANGE.max * (100 + Bosses::Config::MAX_BONUS_PERCENT) / 100)

  belongs_to :user
  belongs_to :project
  belongs_to :reviewer, class_name: "User", optional: true
  # The staff member who has claimed this waiting ship in the review queue, and when the claim was taken or last renewed (Ships::Claim, a soft lock that lapses by itself). Nulled
  # when that staff member is deleted. Written only by Ships::Claim.
  belongs_to :claimed_by, class_name: "User", optional: true
  # Who last saved the review page's draft (`review_draft`), nulled when that staff member is deleted.
  belongs_to :review_draft_updated_by, class_name: "User", optional: true
  # Optional: a draft has no boss yet, and a ship from before the chain may have none. The database refuses to delete a boss that has ships.
  belongs_to :boss, optional: true
  # The ledger rows that reference this ship (approval and streak bonus). Read-only here: only for preloading
  # `coin_breakdown` on lists (`includes(:coin_transactions)`); the ledger itself is written by Coins::Ledger.
  has_many :coin_transactions, as: :reference, inverse_of: false
  has_many :ship_quests, dependent: nil, inverse_of: :ship
  # The reviewer's split of each Lapse recording into art, coding and not working (ShipLapseSplit); the database deletes the rows with the ship.
  has_many :lapse_splits, class_name: "ShipLapseSplit", dependent: nil, inverse_of: :ship
  # The team bonus decision for this ship (flag `team`); rows are deleted with the ship by the database.
  has_one :team_payout, dependent: nil
  # Screenshots (flag `ship_screenshots`; none while it is off). The bytes are not loaded here (ShipImage.without_content);
  # the database deletes them with the ship.
  # `images` is the player's own view: what they submitted, however staff changed the review copy. `staff_images` is the reviewers' view: staff
  # additions included, staff removals left out, in the order staff gave (ShipImage#staff_position).
  has_many :images, -> { without_content.where(staff_added: false).in_order }, class_name: "ShipImage", inverse_of: :ship
  has_many :staff_images, -> { without_content.where(staff_removed: false).order(Arel.sql("COALESCE(staff_position, position), id")) }, class_name: "ShipImage", inverse_of: :ship
  # The database deletes the images with the ship (ON DELETE CASCADE) and a cascade runs no callbacks, so a screenshot kept in R2 would keep its object
  # for good. Queue the keys (same transaction as the delete; prepended so it runs before the ship, and with it the cascade, goes).
  before_destroy :queue_image_objects, prepend: true

  # Set by Ships::Submit when the ship is being sent for review (not saved as a draft): the tutorial question must then be answered. A draft, a
  # ship from before the question existed (tutorial_based nil) and every later change by staff are not asked again.
  attr_accessor :declaration_required

  # Set by Bosses::Assign (or any caller that submits a ship) to insist on a boss: a ship sent for review must have been stamped with one.
  attr_accessor :boss_required

  before_validation :normalize_fields
  # The time of their last ship goes to Loops (Loops::UserSync), and it is the newest ship that is not a draft or withdrawn: a ship sent in, withdrawn
  # or put back moves it, so a change of submitted_at, or of status to anything but a new draft, makes the player due for the next run (rare, and one cheap UPDATE).
  after_commit -> { user&.flag_loops_resync! }, if: -> { saved_change_to_submitted_at? || (saved_change_to_status? && !status_draft?) }

  validates :status, inclusion: { in: STATUSES }
  validates :description, length: { maximum: DESCRIPTION_MAX }
  validates :description, presence: { message: "needs a few words about what you built" }, unless: :status_draft?
  # A playable link is needed to ship; checked when a player ships (Ships::Submit saves with context :submission), so older ships and drafts are untouched.
  validates :demo_url, presence: { message: "is needed so people can try it" }, on: :submission
  validates :repo_url, presence: { message: "is needed so a reviewer can look at your code" }, unless: :status_draft?
  validates :coded_seconds, numericality: { only_integer: true, greater_than: 0 }
  validates :window_start_date, :window_end_date, presence: true
  validates :rejection_reason, length: { maximum: ->(ship) { ship.status_changes_needed? ? CHANGES_MAX : REASON_MAX } }
  validates :approved_hours_reason, length: { maximum: 800 }
  validates :approval_message, length: { maximum: APPROVAL_MESSAGE_MAX }
  SNAPSHOT_FIELDS = %w[description repo_url demo_url].freeze

  # The staff view of a snapshot field: the reviewer's correction when there is one, else what the player wrote. Never shown to the player.
  def snapshot_value(field) = (snapshot_edits || {}).fetch(field.to_s) { self[field] }

  # Puts the reviewer's corrections on this loaded record for staff pages, without marking anything changed, so a later save can never copy them
  # onto the player's own fields.
  def show_snapshot_edits!
    (snapshot_edits || {}).slice(*SNAPSHOT_FIELDS).each { |field, value| self[field] = value }
    clear_attribute_changes(SNAPSHOT_FIELDS)
    self
  end

  validates :reviewer_ai_reason, length: { maximum: REASON_MAX }
  validates :rejection_reason, presence: true, if: :sent_back?
  validates :rejection_reason, absence: true, unless: :sent_back?
  validate :review_todos_are_a_short_list
  validate :next_time_todos_are_a_short_list
  validates :payout_note, length: { maximum: NOTE_MAX }
  # Set by the reviewer on approval: the "Specific Technical Features" the Unified YSWS table asks for.
  validates :technical_features, length: { maximum: DESCRIPTION_MAX }
  validates :submitted_at, presence: true, unless: :status_draft?
  validates :reviewed_at, presence: true, if: -> { status_approved? || sent_back? }
  validate :project_belongs_to_user
  validate :repo_url_is_a_repo
  validate :demo_url_is_https
  validates :made_it_own, length: { maximum: MADE_IT_OWN_MAX }
  validate :tutorial_url_is_https
  validate :tutorial_is_declared, if: :declaration_required
  validate :window_is_consistent
  validate :approved_seconds_in_range
  validates :damage_multiplier_milli, numericality: { only_integer: true, in: MULTIPLIER_MILLI_RANGE }
  validate :boss_is_assigned_on_submit
  validate :window_is_frozen_after_submission, on: :update
  validate :open_ships_per_project, if: :open?

  scope :open_now, -> { where(status: OPEN_STATUSES) }
  scope :waiting, -> { where(status: "submitted") }
  # The ships that deal damage to a boss (and earn its slayer credit): the submitted and approved ones, and a changes-needed ship whose boss had
  # already fallen when it was sent back (`boss_counted`): a defeat is never undone, so that ship keeps its place in the kill while its hours are free
  # to ship again. The new ship's hours that already hit a boss deal nothing (`boss_hit_seconds`, see Bosses::Damage).
  scope :boss_damaging, -> { where(status: WINDOW_STATUSES).or(where(status: "changes_needed", boss_counted: true)) }
  # The ships whose hours cannot be shipped again: the ones that count (submitted or approved), every rejected ship (its project is closed to new ships)
  # and a changes-needed ship whose boss was defeated, whose hours stay spent (Ships::RequestChanges). Not the same as the ships that deal damage
  # (`Bosses::Damage.ships_in`): a spent ship deals none.
  scope :window_taken, -> { where(status: WINDOW_STATUSES + %w[rejected]).or(where(hours_spent: true)) }
  scope :newest_first, -> { order(created_at: :desc, id: :desc) }
  # Staff queue order: waiting ships first, oldest first; everything else after, newest first.
  scope :review_order, lambda {
    order(Arel.sql("(ships.status = 'submitted') DESC, CASE WHEN ships.status = 'submitted' THEN ships.submitted_at END ASC, ships.submitted_at DESC NULLS LAST, ships.id DESC"))
  }

  STATUSES.each do |name|
    define_method(:"status_#{name}?") { status == name }
  end

  def open? = OPEN_STATUSES.include?(status)

  # The same rule as the `window_taken` scope, for a ship already in hand: its window is spoken for (submitted, approved or rejected, or its hours spent).
  def window_taken? = WINDOW_STATUSES.include?(status) || status == "rejected" || hours_spent

  # The player's changes-needed ships that kept their place in a fallen boss's kill (`boss_counted`) and whose hours overlap `names`: matched by Hackatime name, or by project for a
  # legacy ship with none. Rows of [project_id, hackatime_projects, *extra], one read. Ships::Submit freezes the damage they already dealt (`boss_hit_seconds`); the ship pop-up
  # leaves its damage card out when there is any overlap.
  def self.boss_counted_overlapping(user_id:, project_id:, names:, extra: [])
    where(user_id: user_id, status: "changes_needed", boss_counted: true).pluck(:project_id, :hackatime_projects, *extra)
      .select { |held_project_id, held_names, *| held_names.empty? ? held_project_id == project_id : (held_names & names).any? }
  end

  # Sent back by a reviewer, either way.
  def sent_back? = SENT_BACK_STATUSES.include?(status)

  # A submitted ship whose boss has fallen counts for good: its hours were part of the damage that did it, so it cannot be withdrawn (Ships::Withdraw).
  # The page's view of it; the service decides under the boss chain lock.
  def counts_for_good? = status_submitted? && boss.present? && boss.defeated?

  # Can the player still take it back? A draft always; a submitted ship unless it counts for good.
  def withdrawable? = open? && !counts_for_good?

  # The player said this was based on a tutorial, guide, jam or template (nil on ships from before the question: no badge).
  def tutorial_based? = tutorial_based == true

  # Sent back with the tutorial guard's reason (the stored reason is that preset, perhaps followed by ": a note"). Only then does the ship page add the
  # tutorial words: a ship that says yes but was sent back for something else (a link that does not open) must not be told to add features.
  def rejected_as_tutorial?
    sent_back? && rejection_reason.to_s.start_with?(Ships::Config.current.tutorial_rejection_reason)
  end

  # { Date => seconds } from the snapshot, oldest first.
  def daily_seconds_by_date
    daily_seconds.to_h { |date, seconds| [ Date.iso8601(date), Integer(seconds) ] }.sort.to_h
  end

  # The local dates that carried coded time (what the payout is spread over).
  def window_dates = daily_seconds_by_date.keys

  # Whether this is the project's first ship that counts: no EARLIER ship of the project is taken (submitted or approved, or rejected after its boss
  # was defeated). A rejected or withdrawn ship does not count, the same as for the ship window's "previous ship". The first ship's coin
  # deflation starts later (Game::Config#first_ship_deflation_start_seconds).
  def first_on_project?
    project.ships.window_taken.where.not(id: id).where("window_end_date < :start OR (window_end_date = :start AND id < :id)", start: window_start_date, id: id).none?
  end

  # What approval credited, read from the ledger: { base:, bonus: (streak), quests:, total: } in coins (zeros before approval).
  # Uses the preloaded `coin_transactions` when the list loaded them, so a page of ships is one query, not one each.
  def coin_breakdown
    rows = ledger_rows
    base = rows.sum { |kind, amount| kind == "ship_approval" ? amount : 0 }
    bonus = rows.sum { |kind, amount| kind == "streak_bonus" ? amount : 0 }
    quests = rows.sum { |kind, amount| kind == "quest_reward" ? amount : 0 }
    { base: base, bonus: bonus, quests: quests, total: base + bonus + quests }
  end

  # The ledger kinds that are boosts on top of the base coins, besides the streak bonus: the team bonus (flag `team`, Teams::PayShip, which can land a
  # little after approval) and the quest bonus (the quests branch pays one quest_reward row per confirmed quest, keyed quest:<id>:ship:<id>).
  BOOST_KINDS = { crew: "team_bonus", quest: "quest_reward" }.freeze

  # coin_breakdown plus the boosts, for the approval message: { base:, bonus:, crew:, quest:, earned: } where earned is every row that references the ship.
  def coin_lines
    rows = ledger_rows
    sum = ->(kind) { rows.sum { |row_kind, amount| row_kind == kind ? amount : 0 } }
    lines = { base: sum.call("ship_approval"), bonus: sum.call("streak_bonus"), crew: sum.call(BOOST_KINDS.fetch(:crew)), quest: sum.call(BOOST_KINDS.fetch(:quest)) }
    lines.merge(earned: lines.values.sum)
  end

  # The Terra milestone coins whose ledger row points at this ship (the approval that took the person to the line, YswsImport::Milestone::Pay), 0 if none.
  # Kept out of coin_breakdown and coin_lines on purpose: those feed the approval message, and nothing is sent to anyone because of Terra's list.
  def milestone_coins
    ledger_rows.sum { |kind, amount| kind == YswsImport::Milestone::KIND ? amount : 0 }
  end

  private

  def ledger_rows
    if coin_transactions.loaded?
      coin_transactions.select { |row| row.user_id == user_id }.map { |row| [ row.kind, row.amount ] }
    else
      CoinTransaction.where(user_id: user_id, reference_type: self.class.name, reference_id: id).pluck(:kind, :amount)
    end
  end

  def queue_image_objects
    # Lock EVERY screenshot row, not only the ones that have a key now: the backfill sets a key with an UPDATE, which then waits for this transaction
    # and finds the row gone (it throws its object away), instead of slipping a key in after we read and before the cascade deletes the row.
    keys = ShipImage.where(ship_id: id).lock.pluck(:storage_key).compact
    return if keys.empty?

    ImageStore::Deletions.enqueue(keys)
    ImageStore::Deletions.drain_later
  end

  TODO_MAX = 30

  def review_todos_are_a_short_list
    return errors.add(:review_todos, "must be a list") unless review_todos.is_a?(Array)
    return if review_todos.empty?

    errors.add(:review_todos, "only go on a ship that needs changes") unless status_changes_needed?
    errors.add(:review_todos, "can be up to #{TODO_MAX} things") if review_todos.size > TODO_MAX
    errors.add(:review_todos, "must be text") unless review_todos.all? { |item| item.is_a?(String) && item.present? }
  end

  # What a reviewer asked for next time on an approved ship: the same list rules as review_todos, on an approved ship.
  def next_time_todos_are_a_short_list
    return errors.add(:next_time_todos, "must be a list") unless next_time_todos.is_a?(Array)
    return if next_time_todos.empty?

    errors.add(:next_time_todos, "only go on an approved ship") unless status_approved?
    errors.add(:next_time_todos, "can be up to #{TODO_MAX} things") if next_time_todos.size > TODO_MAX
    errors.add(:next_time_todos, "must be text") unless next_time_todos.all? { |item| item.is_a?(String) && item.present? }
  end

  def normalize_fields
    # A browser sends a text box's line breaks as \r\n but its maxlength counts each as one character, so count them the same way here.
    self.description = description.to_s.gsub(/\r\n?/, "\n").strip.presence
    self.repo_url = repo_url.to_s.strip.presence
    self.demo_url = demo_url.to_s.strip.presence
    self.rejection_reason = rejection_reason.to_s.squish.presence
    self.made_it_own = made_it_own.to_s.gsub(/\r\n?/, "\n").strip.presence
    self.tutorial_url = tutorial_url.to_s.strip.presence
    self.made_it_own = self.tutorial_url = nil unless tutorial_based? # the explanation and link only mean something with a "yes"
  end

  def project_belongs_to_user
    errors.add(:project, "must be one of your projects") if project && user_id != project.user_id
  end

  # Same rule and tidying as Project (any git host; a GitHub link lowercase, no "www.", ".git" or trailing slash), through the same normaliser.
  def repo_url_is_a_repo
    return if repo_url.blank?

    normalized = repo_url.start_with?("https://", "HTTPS://") && repo_url.length <= URL_MAX ? Projects::RepoUrl.normalize(repo_url) : nil
    if normalized
      self.repo_url = normalized
    else
      errors.add(:repo_url, "should be a link to your repository, like https://github.com/your-name/your-repo")
    end
  end

  def demo_url_is_https
    return if demo_url.blank?

    if demo_url.length > URL_MAX
      errors.add(:demo_url, "is too long (the limit is #{URL_MAX} characters)")
    elsif (uri = parse_https(demo_url))
      self.demo_url = uri.to_s
    else
      errors.add(:demo_url, "should be a full link starting with https://")
    end
  end

  def tutorial_url_is_https
    return if tutorial_url.blank?

    if tutorial_url.length > URL_MAX
      errors.add(:tutorial_url, "is too long (the limit is #{URL_MAX} characters)")
    elsif (normalized = Tutorial.normalize_url(tutorial_url))
      self.tutorial_url = normalized
    else
      errors.add(:tutorial_url, "should be a full link starting with https://")
    end
  end

  # Sending a ship for review needs an answer to "is this based on a tutorial?", and a "yes" needs the player's own words about what they
  # changed or added (the minimum is game.yml ships.tutorial_own_min_chars, counted after extra spaces and line breaks are collapsed).
  def tutorial_is_declared
    if tutorial_based.nil?
      errors.add(:tutorial_based, "Tell us whether this is based on a tutorial, guide, jam or template.")
    elsif tutorial_based? && Tutorial.own_length(made_it_own) < (minimum = Ships::Config.current.tutorial_own_min_chars)
      errors.add(:made_it_own, "Tell us what you changed or added to make it your own (at least #{minimum} characters, you have #{Tutorial.own_length(made_it_own)}).")
    end
  end

  def parse_https(text)
    return if text.match?(/[[:space:][:cntrl:]]/)

    uri = URI.parse(text)
    return unless uri.is_a?(URI::HTTPS) && uri.host.present? && uri.host.include?(".") && uri.userinfo.nil?

    uri.host = uri.host.downcase
    uri
  rescue URI::InvalidURIError
    nil
  end

  def window_is_consistent
    errors.add(:window_end_date, "cannot be before the start") if window_start_date && window_end_date && window_end_date < window_start_date
    return unless daily_seconds.is_a?(Hash)

    positive = daily_seconds.values.all? { |seconds| seconds.is_a?(Integer) && seconds.positive? }
    errors.add(:daily_seconds, "must add up to the coded time") unless positive && daily_seconds.values.sum == coded_seconds
  end

  def approved_seconds_in_range
    if status_approved?
      errors.add(:approved_seconds, "is needed to approve a ship") if approved_seconds.nil?
    elsif approved_seconds
      errors.add(:approved_seconds, "can only be set on an approved ship")
    end
    return unless approved_seconds

    errors.add(:approved_seconds, "must be more than zero") unless approved_seconds.positive?
    errors.add(:approved_seconds, "cannot be more than the hours coded") if coded_seconds && approved_seconds > coded_seconds
  end

  # Once submitted, the snapshot of what was coded never changes.
  def window_is_frozen_after_submission
    return if status_was == "draft"

    frozen = %w[coded_seconds window_start_date window_end_date daily_seconds hackatime_projects project_id user_id tutorial_based made_it_own tutorial_url
                boss_id damage_multiplier_milli]
    errors.add(:base, "A submitted ship's hours, boss and tutorial answer cannot change") if frozen.any? { |attribute| will_save_change_to_attribute?(attribute) }
  end

  # The draft-to-submitted step is where a ship gets its boss; a ship that goes to review without one would never hit anything. Only that step
  # is checked (or any save of a ship whose caller asked, `boss_required`): a ship from before the chain has no boss, and staff can still
  # approve, reject or withdraw it.
  def boss_is_assigned_on_submit
    submitting = status_submitted? && persisted? && status_was == "draft"
    errors.add(:boss, "must be set when a ship is submitted") if (submitting || (boss_required && status_submitted?)) && boss_id.nil?
  end

  # One draft per project (the database keeps that one too). Waiting ships are not limited: the player can ship again before any is reviewed.
  def open_ships_per_project
    return unless project_id

    others = self.class.open_now.where(project_id: project_id)
    others = others.where.not(id: id) if persisted?
    errors.add(:base, "This project already has a draft ship") if status_draft? && others.exists?(status: "draft")
  end
end
