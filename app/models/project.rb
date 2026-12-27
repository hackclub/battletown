# Something a teen is building. A user has many but exactly one is the active one at a time
# (`active`, backed by a partial unique index). Hackatime projects attach through HackatimeLink; `User#active_project` is the
# one other features should read. (The `status` column is no longer read or written: every project is an ordinary project. It is dropped in a later cleanup.)
class Project < ApplicationRecord
  KINDS = User::PROJECT_KINDS
  REVIEW_STATUSES = %w[unreviewed ok flagged].freeze # staff only; see ProjectReview and projects/battletown/specs/contract.md "Project review"
  GUIDE_KEYS = %w[sd playground].freeze # nil for none; unused: guides are not built, the app links to Jams instead (Jams::URL)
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
  # New links can tie the project to a record of another program (Ships::ShippedElsewhere, flag `trim_shipped_elsewhere`).
  after_commit -> { Ships::ShippedElsewhere.request(self) }, on: :update, if: -> { saved_change_to_repo_url? || saved_change_to_demo_url? }
  after_commit -> { user&.flag_loops_resync! }, if: -> { saved_change_to_active? || (active? && saved_change_to_name?) }
  # Deleting the active project, when no other takes its place (nothing is saved then), leaves them with none.
  after_destroy_commit -> { user&.flag_loops_resync! }, if: :active?

  validates :name, length: { maximum: NAME_RANGE.max }
  validates :kind, inclusion: { in: KINDS }
  validates :idea, length: { maximum: IDEA_MAX }
  validates :review_status, inclusion: { in: REVIEW_STATUSES }
  validates :guide_key, inclusion: { in: GUIDE_KEYS }, allow_nil: true
  validate :repo_url_is_a_repo
  validate :demo_url_is_https
  validate :tutorial_url_is_https

  scope :oldest_first, -> { order(:created_at, :id) }
  scope :newest_first, -> { order(created_at: :desc, id: :desc) }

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

  # A project with a ship waiting for review or already approved is kept (its history backs the coins). So is one with a rejected
  # ship, or one sent back for changes after its boss fell (deleting it would free those spent hours).
  def deletable? = ships.window_taken.none?

  # The ship that closed this project to new ships: its latest rejected ship (Ships::Reject), unless a ship was sent AFTER it was rejected (only possible
  # from before rejecting closed the project: the newer ship reopens it). A ship sent before the rejection (a project can have two waiting) does not
  # reopen it. Nil when no ship was rejected. A draft or a withdrawn ship is not a decision.
  def rejected_ship = decided_ship("rejected")

  # The latest changes-needed ship the player has not answered yet (same rule as `rejected_ship`): no ship was sent after it was decided. Where "Fix and
  # ship again" starts. Nil when there is none.
  def changes_needed_ship = decided_ship("changes_needed")

  # Every changes-needed ship the player has not answered yet, oldest first: all their to-dos are still to do.
  def changes_needed_ships
    found = self.class.decision_ships(ships.where(status: Ship::DECISION_STATUSES).select(:id, :status, :reviewed_at, :submitted_at).to_a, "changes_needed")
    ships.where(id: found.map(&:id)).order(:id).to_a
  end

  def decided_ship(status)
    found = self.class.decision_ship(ships.where(status: Ship::DECISION_STATUSES).select(:id, :status, :reviewed_at, :submitted_at).to_a, status)
    found && ships.find(found.id)
  end
  private :decided_ship

  # The newest ship with `status` among `ships` (any order; each needs id, status, reviewed_at and submitted_at), unless a ship was sent after it was
  # decided. Works on ships already loaded, so a page of cards asks the database nothing more.
  def self.decision_ship(ships, status) = decision_ships(ships, status).last

  # Every ship with `status` that no ship sent after it was decided has answered, oldest first (two ships sent back at once both still need their fixes).
  def self.decision_ships(ships, status)
    ships.select { |ship| ship.status == status }.sort_by(&:id).reject do |decided|
      ships.any? { |ship| ship.id != decided.id && Ship::DECISION_STATUSES.include?(ship.status) && decided.reviewed_at && ship.submitted_at && ship.submitted_at > decided.reviewed_at }
    end
  end

  # Names of the Hackatime projects linked to this project, in link order.
  def hackatime_project_names = hackatime_links.order(:id).pluck(:hackatime_project)

  # Makes this the user's single active project. Locking the user serialises concurrent switches; the partial
  # unique index is the backstop.
  def make_active!
    user.with_lock do
      user.projects.where(active: true).where.not(id: id).update_all(active: false, updated_at: Time.current)
      update!(active: true) unless active?
    end
    true
  end

  # Deletes the project (its links and suggestions go with it) and hands the active flag on to the user's newest remaining project.
  def discard!
    user.with_lock do
      lock! # reloads this project: the copy in hand may be old
      was_active = active?
      destroy!
      self.class.promote_for(user) if was_active
    end
  end

  def self.promote_for(user)
    replacement = user.projects.newest_first.first
    replacement&.update!(active: true)
    replacement
  end

  private

  # discard! reloads (lock!) the project inside the user's lock before it reads whether it is active. The copy in hand may be old (the page was
  # loaded, then the player or the auto switch chose another project): going by it would hand the active flag on when this project no longer holds it, or leave it
  # when it does. The rule: removing a project that is not active never changes which one is; the active one hands over to the newest one.

  # A new project is the active one only when the user has none yet; callers never choose (see make_active!).
  def claim_active_slot
    self.active = user.present? && user.projects.where(active: true).none?
  end

  def normalize_fields
    self.name = name.to_s.squish
    self.idea = idea.to_s.gsub(/\r\n?/, "\n").strip.presence # a line break counts as one character, as in the text box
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
end
