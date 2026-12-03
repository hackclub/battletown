# One answer to the NPS survey (feature flag `nps`, see app/services/nps/**): a 1 to 10 score (the database and this model still accept the 0
# that the first version of the survey allowed, so old rows stay valid; Nps::Submit only takes ASKED_SCORES now) and two optional short free-text
# answers, "What are we doing well?" (`doing_well`) and "How can we improve?" (`improve`). One per person per prompt window (unique
# index). The free text comes from a teen, so it can hold personal data: plain text only, at most TEXT_MAX characters each, shown to
# staff only and emptied by `bin/rails nps:prune` after `nps.comment_retention_days`. Deleted with the user (ON DELETE CASCADE).
#
# `source` says which channel took the answer: the in-app mascot (`orpheus`) or the same bubble on a phone (`strip`). `slack_dm` is only on
# answers given through the Slack link survey that existed before 2026-12-02 (removed: the survey is in-app only); those rows are kept.
# `comment` is the legacy single free-text column of the first version of the survey: nothing writes it any more, the prune still
# empties it, and it answers neither new question. There is no email here: the address is read from the user when it is needed.
class NpsResponse < ApplicationRecord
  SCORES = (0..10).freeze # every score a row may hold (0 only on answers from before the scale became 1 to 10)
  ASKED_SCORES = (1..10).freeze # what a person can pick now, in every channel
  TEXT_MAX = 300 # mirrors the nps_responses_*_length_check constraints
  SOURCES = %w[slack_dm orpheus strip].freeze # every source a row may hold (slack_dm only on older rows)
  IN_APP_SOURCES = %w[orpheus strip].freeze # what a new answer can come from
  TEXT_COLUMNS = %i[doing_well improve].freeze

  belongs_to :user
  # The outbox row of the Airtable push (see Nps::AirtablePush); deleted by the database with the response.
  has_one :airtable_push, class_name: "NpsAirtablePush", dependent: nil

  # After the answer is committed, never inside its transaction: the push is only ever queued, and a problem there must not touch the answer.
  after_create_commit { Nps::AirtablePush.enqueue(self) }

  validates :score, inclusion: { in: SCORES }, numericality: { only_integer: true }
  validates :source, inclusion: { in: SOURCES }
  validates :comment, :doing_well, :improve, length: { maximum: TEXT_MAX }, allow_nil: true
  validates :answered_at, :prompt_window_date, presence: true
  validates :prompt_window_date, uniqueness: { scope: :user_id }
  validate :free_text_is_plain_text

  scope :newest_first, -> { order(answered_at: :desc, id: :desc) }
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

  private

  def free_text_is_plain_text
    %i[comment doing_well improve].each do |column|
      errors.add(column, "can only be plain text") if self[column]&.match?(/[[:cntrl:]]/)
    end
  end
end
