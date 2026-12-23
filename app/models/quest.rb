# A daily quest: a small feature challenge staff write by hand ("add a feature involving ducks to your project"), with a title, a
# description, an optional picture and the day it goes live (`starts_on`; `ends_on` is the same day). Several can share a day
# (staff aim for one of each difficulty, config quests.difficulties). Nothing is generated.
#
# A player attaches quests to a ship at submission (ShipQuest, Quests::Attach) on the day they go live (plus `attach_window_days` more, 0 now), for longer if they selected it (held, see Quests::Board), and a
# reviewer confirms the ones really done (Quests::Bonus pays each its difficulty percent, one per difficulty, up to 3). The old weekly quests (goal checks and flat coins) are
# kept as `legacy` rows: no screen, scope or payout reads them any more.
#
# A quest can be changed or deleted until its day has begun anywhere on Earth (`started?`, the same rule as a boss week, Game::Weeks.started?);
# after that people may already be working on it. The picture is the same safe WebP re-encode as a shop picture.
class Quest < ApplicationRecord
  # The latest time zone on Earth (UTC-12): a day that is already over there is over everywhere, so no quest can be scheduled on it.
  LATEST_ZONE = "Etc/GMT+12".freeze
  CONTENT_TYPE = "image/webp".freeze

  has_many :ship_quests, dependent: nil, inverse_of: :quest
  has_many :completions, class_name: "QuestCompletion", dependent: nil, inverse_of: :quest

  before_validation :take_ends_on_from_day
  # A browser sends a text box's line breaks as \r\n; its maxlength counts each as one.
  normalizes :description, with: ->(text) { text.gsub(/\r\n?/, "\n") }

  before_save :take_ends_on_from_day # also when a test saves without validating

  validates :title, presence: true
  validates :description, presence: true
  validates :starts_on, presence: true
  validates :difficulty, inclusion: { in: ->(_quest) { Quests::Config.current.tiers }, message: "is not one of the difficulties" }
  validate :text_fits_config
  validate :day_not_over, on: :create
  validate :day_fixed_once_started, on: :update
  validate :fixed_once_started, on: :update

  scope :daily, -> { where(legacy: false) }
  scope :chronological, -> { order(:starts_on, :id) }
  scope :without_content, -> { select(column_names - [ "image_content" ]) }
  # What a player whose local date is `date` may still attach: live today or in the window before it, never one that has not gone live for them.
  scope :attachable_on, ->(date, window: Quests::Config.current.attach_window_days) { daily.where(starts_on: (date - window)..date) }

  # { Date => [quests] } for a range of days, oldest quest first within a day, for the schedule page.
  def self.schedule(range) = daily.without_content.where(starts_on: range).chronological.group_by(&:starts_on)

  def self.latest_zone_today(now: Time.current) = now.in_time_zone(LATEST_ZONE).to_date

  def started?(now: Time.current)
    return false if starts_on.nil?

    Game::Weeks.started?(self, now: now)
  end

  # What this quest adds when a reviewer confirms it, in percent, and the words a player and a reviewer see ("Hard · +15%").
  def bonus_percent = Quests::Config.current.percent(difficulty)

  def difficulty_label = Quests::Config.current.label(difficulty)

  # Easiest first, then oldest first: how a day's quests are listed.
  def self.tier_order(quests, config: Quests::Config.current)
    quests.sort_by { |quest| [ config.tiers.index(quest.difficulty) || config.tiers.size, quest.id ] }
  end

  def image? = image_sha256.present?

  def image_path = (Rails.application.routes.url_helpers.quest_image_path(id, v: image_sha256.first(12)) if persisted? && image?)

  # Keeps the re-encoded picture (a ShipImages::Processed) in place of any older one.
  def attach_image(processed)
    assign_attributes(image_content: processed.content, image_width: processed.width, image_height: processed.height, image_sha256: processed.sha256)
  end

  def remove_image = assign_attributes(image_content: nil, image_width: nil, image_height: nil, image_sha256: nil)

  def self.human_attribute_name(attribute, options = {})
    { "starts_on" => "Day it goes live" }.fetch(attribute.to_s) { super }
  end

  private

  def take_ends_on_from_day = (self.ends_on = starts_on if starts_on)

  def text_fits_config
    config = Quests::Config.current
    errors.add(:title, "can be at most #{config.title_max_chars} characters") if title.to_s.strip.length > config.title_max_chars
    errors.add(:description, "can be at most #{config.description_max_chars} characters") if description.to_s.strip.length > config.description_max_chars
  end

  def day_not_over
    errors.add(:starts_on, "is a day that is already over") if starts_on && starts_on < self.class.latest_zone_today
  end

  # A quest that has gone live keeps its day; one that has not may move to another day that is not over.
  def day_fixed_once_started
    return unless starts_on_changed? && starts_on_was

    errors.add(:base, "A quest that has gone live can't be moved") if Game::Weeks.started?(Struct.new(:starts_on).new(starts_on_was))
    errors.add(:starts_on, "is a day that is already over") if starts_on && starts_on < self.class.latest_zone_today
  end

  def fixed_once_started
    return unless changed.any? { |name| %w[title description image_sha256 difficulty].include?(name) }

    errors.add(:base, "This quest has already gone live, so it can't be changed") if started?
  end
end
