# One person's survey entry for one local day (feature flag `nps`, see app/services/nps/**): an optional 1 to 10 score (the database and this
# model still accept the 0 that the first version of the survey allowed, so old rows stay valid; new answers only take ASKED_SCORES) and two
# optional free-text answers, "What are we doing well?" (`doing_well`) and "How can we improve?" (`improve`).
#
# One entry per person per local day (`answered_on`, the person's local date of the answer; unique index). A later answer the same day, from
# Orpheus or the /feedback page, is merged into it by Nps::DayEntry: its text is added to the end of the matching box (joined with
# TEXT_JOINER), and a new score replaces the old one. An entry with no score is written feedback only: the score maths (Nps::Stats, the
# insights view) skip it. `prompt_window_date` is the Orpheus prompt window a score answered (Nps::Submit checks it), or the local date for an
# entry that has no score yet; it is no longer unique.
#
# The times: `answered_at` is when the score was given (the newest one), or when the entry was started while it has none; text added later
# does not move it, so a score is counted on the day it was given. `text_written_at` is when text was last written into the entry (nil while
# it has none; a later score does not move it). `text_added_at` is when a later answer added text (nil when the text was all written at
# once), for /admin/nps. `last_answer_at` is the latest of them: what Airtable's answered_at gets.
#
# The free text comes from a teen, so it can hold personal data: plain text only, at most TEXT_MAX characters per answer and
# STORED_TEXT_MAX per box for the whole day, shown to staff only and emptied by `bin/rails nps:prune` after `nps.comment_retention_days`.
# Deleted with the user (ON DELETE CASCADE).
#
# `source` says which channel took the answer (the score, once there is one): the in-app mascot (`orpheus`), the same bubble on a phone
# (`strip`) or the /feedback page (`link`). `slack_dm` is only on answers given through the Slack link survey that existed before 2026-12-02
# (removed: the survey is in-app only); those rows are kept. `comment` is the legacy single free-text column of the first version of the
# survey: nothing writes it any more, the prune still empties it, and it answers neither new question. There is no email here: the address
# is read from the user when it is needed.
class NpsResponse < ApplicationRecord
  SCORES = (0..10).freeze # every score a row may hold (0 only on answers from before the scale became 1 to 10)
  ASKED_SCORES = (1..10).freeze # what a person can pick now, in every channel
  TEXT_MAX = 300 # one answer to one box; also the legacy comment (mirrors nps_responses_comment_length_check)
  STORED_TEXT_MAX = 2000 # one box for the whole day (mirrors nps_responses_doing_well_length_check and nps_responses_improve_length_check)
  TEXT_JOINER = " / ".freeze # between two answers to the same box on the same day (the text is one line, so no newline)
  SOURCES = %w[slack_dm orpheus strip link].freeze # every source a row may hold (slack_dm only on older rows)
  IN_APP_SOURCES = %w[orpheus strip link].freeze # what a new answer can come from
  TEXT_COLUMNS = %i[doing_well improve].freeze

  belongs_to :user
  # The visit the answering request belonged to (Analytics::Controller#analytics_visit_if_any), nil for Slack DM answers and older entries.
  belongs_to :analytics_visit, optional: true
  # The outbox row of the Airtable push (see Nps::AirtablePush); deleted by the database with the response.
  has_one :airtable_push, class_name: "NpsAirtablePush", dependent: nil

  # After the answer is committed, never inside its transaction: the push is only ever queued, and a problem there must not touch the answer.
  after_create_commit { Nps::AirtablePush.enqueue(self) }

  before_validation :set_answered_on, on: :create
  before_create :set_answered_on, :set_text_written_at # also when validations are skipped

  validates :score, inclusion: { in: SCORES }, numericality: { only_integer: true }, allow_nil: true
  validates :source, inclusion: { in: SOURCES }
  validates :comment, length: { maximum: TEXT_MAX }, allow_nil: true
  validates :doing_well, :improve, length: { maximum: STORED_TEXT_MAX }, allow_nil: true
  validates :answered_at, :answered_on, :prompt_window_date, presence: true
  validates :answered_on, uniqueness: { scope: :user_id }
  validate :free_text_is_plain_text

  scope :newest_first, -> { order(answered_at: :desc, id: :desc) }
  # Entries that carry a score: the only ones the score maths count.
  scope :scored, -> { where.not(score: nil) }
  # Any of the two answers, or the legacy comment, is still there (the prune empties them all after 90 days).
  scope :with_free_text, -> { where.not(comment: nil).or(where.not(doing_well: nil)).or(where.not(improve: nil)) }

  # Typed text becomes a stored answer: no control characters (a newline becomes a space), one space between words, nil when nothing
  # is left. Escaping happens where it is shown (ERB); nothing here treats it as HTML.
  def self.clean_text(text)
    cleaned = text.to_s.gsub(/[[:cntrl:]]/, " ").squish
    cleaned.presence
  end

  # True when the person wrote at least one of the two answers.
  def free_text? = TEXT_COLUMNS.any? { |column| self[column].present? }

  def scored? = !score.nil?

  # When the person last added to this entry: the score's time or the last text's, whichever is later.
  def last_answer_at = [ answered_at, text_written_at ].compact.max

  private

  # The person's local date of the answer (Hours::Days), unless the caller already said which day it is.
  def set_answered_on
    self.answered_on ||= Hours::Days.local_date(answered_at, user) if answered_at && user
  end

  # Text written with the entry's first answer was written when it was given, unless the caller already said when.
  def set_text_written_at
    self.text_written_at ||= answered_at if free_text?
  end

  def free_text_is_plain_text
    %i[comment doing_well improve].each do |column|
      errors.add(column, "can only be plain text") if self[column]&.match?(/[[:cntrl:]]/)
    end
  end
end
