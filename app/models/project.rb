# Something a teen is building. A user has many (MAX_PER_USER) but exactly one is the active one at a time
# (`active`, backed by a partial unique index); `status` is separate: archived projects are tucked away and can
# never be the active one. Hackatime projects attach through HackatimeLink; `User#active_project` is the
# one other features should read.
class Project < ApplicationRecord
  KINDS = User::PROJECT_KINDS
  STATUSES = %w[active archived].freeze
  REVIEW_STATUSES = %w[unreviewed ok flagged].freeze # staff only; see ProjectReview and projects/battletown/specs/contract.md "Project review"
  GUIDE_KEYS = %w[sd playground].freeze # nil for none; unused: guides are not built, the app links to Jams instead (Jams::URL)
  MAX_PER_USER = 10
  NAME_RANGE = 0..60 # a project may have no name yet (see #display_name)
  NO_NAME = "Your project".freeze # what a nameless project is called everywhere
  IDEA_MAX = 500
  URL_MAX = 300
  DANGLING_TAIL = /(?:[\s,;:\-]+(?:a|an|the|in|of|on|to|and|or|for|with|where|that|is|are))*[\s,;:\-]*\z/i # a cut-off title should not end on "in"
  DEFAULT_NAME_MAX = 50 # a derived name, well inside NAME_RANGE so it still fits a card
  ELLIPSIS = "…".freeze
  LEADING_PUNCTUATION = /\A[\s.,;:!?\-–…]+/
  TRAILING_PUNCTUATION = /[\s.,;:!?\-–]+\z/
  KIND_NAMES = { "game" => "My game", "website" => "My website", "app" => "My app", "tool" => "My tool",
                 "hardware" => "My hardware project" }.freeze

  belongs_to :user
  has_many :hackatime_links, dependent: :destroy
  has_many :link_suggestions, dependent: :destroy
  has_many :ships, dependent: :destroy
  has_one :imported_ship, -> { listed }, dependent: nil # (the database deletes it with the project; `listed` leaves out its picture bytes) the ship from another YSWS (Crescent) this project was made from, if any (YswsImport)
  # Staff review history (deleted with the project by the database). The teen never sees it; the denormalised
  # `review_status` / `reviewed_at` are written only by Projects::Review, never through the project form.
  has_many :project_reviews, -> { latest_first }, inverse_of: :project

  before_validation :normalize_fields
  before_validation :claim_active_slot, on: :create
  # The current project (the active one) and its name go to Loops (Loops::UserSync): the owner is due for the next run when either changes.
  after_commit -> { user&.flag_loops_resync! }, if: -> { saved_change_to_active? || (active? && saved_change_to_name?) }
  # Deleting the active project, when no other takes its place (nothing is saved then), leaves them with none.
  after_destroy_commit -> { user&.flag_loops_resync! }, if: :active?

  validates :name, length: { maximum: NAME_RANGE.max }
  validates :kind, inclusion: { in: KINDS }
  validates :idea, length: { maximum: IDEA_MAX }
  validates :status, inclusion: { in: STATUSES }
  validates :review_status, inclusion: { in: REVIEW_STATUSES }
  validates :guide_key, inclusion: { in: GUIDE_KEYS }, allow_nil: true
  validate :repo_url_is_a_repo
  validate :demo_url_is_https
  validate :tutorial_url_is_https
  validate :within_project_limit, on: :create
  validate :archived_cannot_be_active

  scope :live, -> { where(status: "active") }
  scope :archived, -> { where(status: "archived") }
  scope :oldest_first, -> { order(:created_at, :id) }
  scope :newest_first, -> { order(created_at: :desc, id: :desc) }

  STATUSES.each do |name|
    define_method(:"status_#{name}?") { status == name }
  end

  REVIEW_STATUSES.each do |name|
    define_method(:"review_#{name}?") { review_status == name }
  end

  # A title for a project the user has not named: the first sentence of the idea, whole when it is short, else cut
  # at a word and ended with an ellipsis so it never reads as a finished sentence; "My <kind>" when there is no idea.
  def self.default_name(kind:, idea:)
    sentence = idea.to_s.split(/(?<=[.!?])\s+|\n/).first.to_s.squish.sub(LEADING_PUNCTUATION, "")
    title = shorten(sentence.sub(TRAILING_PUNCTUATION, ""))
    title = title[0].upcase + title[1..] if title.present?
    title.presence || KIND_NAMES.fetch(kind.to_s, "My project")
  end

  def self.shorten(title)
    return title if title.length <= DEFAULT_NAME_MAX

    room = DEFAULT_NAME_MAX - ELLIPSIS.length
    head = +""
    title.each_grapheme_cluster do |cluster| # never split an emoji
      break if head.length + cluster.length > room

      head << cluster
    end
    head = head.sub(/\s+\S*\z/, "") if head.include?(" ") && !title[head.length].to_s.match?(/\s/) # drop a half-cut word
    head = head.sub(TRAILING_PUNCTUATION, "").sub(DANGLING_TAIL, "").sub(TRAILING_PUNCTUATION, "")
    head.empty? ? "" : head + ELLIPSIS
  end
  private_class_method :shorten

  # The name to show anywhere a person or a staff member reads it: the project's own name, or "Your project" until it has one.
  # Every view, message and flash goes through this, never `name` directly.
  def display_name = name.presence || NO_NAME

  # A project takes the name of the first Hackatime project linked to it when it has none yet. A name the person gave stays.
  def adopt_name_from(hackatime_project)
    return false if name.present?

    named = update_columns(name: hackatime_project.to_s.squish.first(NAME_RANGE.max), updated_at: Time.current)
    user&.flag_loops_resync! if active? # update_columns runs no hooks, and the current project's name is a Loops property
    named
  end

  # A project with a ship waiting for review or already approved is kept (its history backs the coins); archive it instead. So is one with a rejected
  # ship, or one sent back for changes after its boss fell (deleting it would free those spent hours).
  def deletable? = ships.window_taken.none?

  # The ship that closed this project to new ships: its latest rejected ship (Ships::Reject), unless a ship was sent AFTER it was rejected (only possible
  # from before rejecting closed the project: the newer ship reopens it). A ship sent before the rejection (a project can have two waiting) does not
  # reopen it. Nil when no ship was rejected. A draft or a withdrawn ship is not a decision.
  def rejected_ship = decided_ship("rejected")

  # The latest changes-needed ship the player has not answered yet (same rule as `rejected_ship`): no ship was sent after it was decided. Where "Fix and
  # ship again" starts. Nil when there is none.
  def changes_needed_ship = decided_ship("changes_needed")

  def decided_ship(status)
    found = self.class.decision_ship(ships.where(status: Ship::DECISION_STATUSES).select(:id, :status, :reviewed_at, :submitted_at).to_a, status)
    found && ships.find(found.id)
  end
  private :decided_ship

  # The newest ship with `status` among `ships` (any order; each needs id, status, reviewed_at and submitted_at), unless a ship was sent after it was
  # decided. Works on ships already loaded, so a page of cards asks the database nothing more.
  def self.decision_ship(ships, status)
    decided = ships.select { |ship| ship.status == status }.max_by(&:id)
    return unless decided

    answered = ships.any? { |ship| ship.id != decided.id && Ship::DECISION_STATUSES.include?(ship.status) && decided.reviewed_at && ship.submitted_at && ship.submitted_at > decided.reviewed_at }
    decided unless answered
  end

  # Names of the Hackatime projects linked to this project, in link order.
  def hackatime_project_names = hackatime_links.order(:id).pluck(:hackatime_project)

  # Makes this the user's single active project. Locking the user serialises concurrent switches; the partial
  # unique index is the backstop. Archived projects cannot be activated (returns false).
  def make_active!
    return false unless status_active?

    user.with_lock do
      user.projects.where(active: true).where.not(id: id).update_all(active: false, updated_at: Time.current)
      update!(active: true) unless active?
    end
    true
  end

  # Tucks the project away. If it was the active one, the user's newest remaining live project takes over so
  # there is still something to log time against; returns that project (or nil).
  def archive!
    user.with_lock do
      lock! # reloads this project: the copy in hand may be old
      was_active = active?
      update!(status: "archived", active: false)
      promote_replacement if was_active
    end
  end

  def unarchive!
    update!(status: "active")
    # Nothing active yet (their only live project was archived)? This one becomes it.
    user.with_lock { make_active! if user.projects.where(active: true).none? }
    true
  end

  # Deletes the project (its links and suggestions go with it) and hands the active flag on like archive! does.
  def discard!
    user.with_lock do
      lock! # reloads this project: the copy in hand may be old
      was_active = active?
      destroy!
      self.class.promote_for(user) if was_active
    end
  end

  def self.promote_for(user)
    replacement = user.projects.live.newest_first.first
    replacement&.update!(active: true)
    replacement
  end

  private

  def promote_replacement = self.class.promote_for(user)

  # archive! and discard! reload (lock!) the project inside the user's lock before they read whether it is active. The copy in hand may be old (the page was
  # loaded, then the player or the auto switch chose another project): going by it would hand the active flag on when this project no longer holds it, or leave it
  # when it does. The rule: removing or archiving a project that is not active never changes which one is; the active one hands over to the newest live one.

  # A new project is the active one only when the user has none yet; callers never choose (see make_active!).
  def claim_active_slot
    self.active = status_active? && user.present? && user.projects.where(active: true).none?
  end

  def normalize_fields
    self.name = name.to_s.squish
    self.idea = idea.to_s.strip.presence
    self.repo_url = with_https(repo_url.to_s.strip.presence)
    self.demo_url = with_https(demo_url.to_s.strip.presence)
    self.guide_key = guide_key.presence
    # The tutorial guard: what the player last said when shipping (nil = never asked). The link only means something with a "yes".
    self.tutorial_url = based_on_tutorial == true ? tutorial_url.to_s.strip.presence : nil
  end

  # A link typed without its scheme ("github.com/me/repo.git/", "www.my-game.com/play") is the link with https:// in front of it; anything that does not
  # start like a web address (spaces, another scheme, no dot) is left as typed, and the validators below refuse it.
  BARE_LINK = %r{\A(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}(?::\d{2,5})?(?:[/?#]\S*)?\z}i

  def with_https(text) = text&.match?(BARE_LINK) ? "https://#{text}" : text

  # Input must be https and a link to a repository on any git host (GitHub, GitLab, Codeberg, a self-hosted one...). "www.", ".git", a trailing slash and a GitHub link's capitals are tidied (RepoUrl), anything else is refused.
  def repo_url_is_a_repo
    return if repo_url.blank?

    normalized = repo_url.start_with?("https://", "HTTPS://") ? Projects::RepoUrl.normalize(repo_url) : nil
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

  def parse_https(text)
    return if text.match?(/[[:space:][:cntrl:]]/)

    uri = URI.parse(text)
    return unless uri.is_a?(URI::HTTPS) && uri.host.present? && uri.host.include?(".") && uri.userinfo.nil?

    uri.host = uri.host.downcase
    uri
  rescue URI::InvalidURIError
    nil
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

  def within_project_limit
    return unless user && user.projects.where.not(id: id).count >= MAX_PER_USER

    errors.add(:base, "You can have up to #{MAX_PER_USER} projects. Delete one you no longer need to add another")
  end

  def archived_cannot_be_active
    errors.add(:active, "project cannot be archived") if active? && status_archived?
  end
end
