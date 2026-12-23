# A name in the list staff keep at /admin/bosses/names. Each new boss is named by a random one (Bosses::Pool); the boss copies the text, so
# editing or deleting a name never renames a boss that exists, and a delete here is always safe. Case-insensitive unique (a database index
# on lower(name)). Nothing here is about a person.
class BossName < ApplicationRecord
  LENGTH = 1..Boss::NAME_LENGTH.max

  # What a name may not hold, because a name is shown to every player: control characters (NUL included, which the database cannot store),
  # invisible format characters (zero-width spaces, soft hyphen, U+202E and the other text-direction overrides and isolates, tag characters),
  # private-use characters and the blank "letters" (Hangul fillers, braille blank) that draw nothing. Letters of any script and emoji are
  # fine; so are the zero-width non-joiner and joiner when ONE sits between a letter, mark or emoji and a letter, mark or emoji. Persian,
  # Arabic and the Indic scripts need them inside a word, and the joiner is what makes a family or a profession emoji one picture. At the
  # start, at the end, doubled or next to a space they draw nothing, so they stay refused.
  HIDDEN = /[\p{Cc}\p{Cf}\p{Co}\p{Zl}\p{Zp}\u034F\u115F\u1160\u2800\u3164\uFFA0]/
  JOINER_INSIDE = /(?<=[\p{L}\p{M}\p{Extended_Pictographic}\u{1F3FB}-\u{1F3FF}])[\u200C\u200D](?=[\p{L}\p{M}\p{Extended_Pictographic}])/
  # A name of nothing but marks and spaces (a lone variation selector, a stack of accents) draws no letter at all.
  MARKS_ONLY = /\A[\p{M}\p{Zs}]+\z/
  HIDDEN_MESSAGE = "can't contain control, invisible or text-direction characters".freeze

  normalizes :name, with: ->(name) { name.to_s.squish }

  validates :name, length: { in: LENGTH }
  validate :name_is_visible
  # Skipped for a hidden character: the query would carry a NUL byte to the driver, which raises instead of answering.
  validates :name, uniqueness: { case_sensitive: false, message: "is already in the list" }, unless: :hidden_characters?

  scope :alphabetical, -> { order(Arel.sql("lower(name)"), :id) }

  def self.hidden_characters?(text)
    plain = text.to_s.scrub.gsub(JOINER_INSIDE, "")
    plain.match?(HIDDEN) || plain.match?(MARKS_ONLY)
  end

  def hidden_characters? = self.class.hidden_characters?(name)

  private

  def name_is_visible
    errors.add(:name, HIDDEN_MESSAGE) if hidden_characters?
  end
end
