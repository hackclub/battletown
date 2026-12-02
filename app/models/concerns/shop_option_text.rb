# What a shop option group and an option share: a key set once, and a short label staff write (Colour, Black). The label is shown to
# players and goes into the CSV and the staff queue, so it is cleaned on the way in: tidied whitespace, NFC, and no bidirectional
# override or isolate characters (they can make a label read as something else, or flip the text around it). A control character is
# refused rather than silently dropped. Players never write one: only staff, at /admin/shop/:key/options.
module ShopOptionText
  extend ActiveSupport::Concern

  KEY_FORMAT = /\A[a-z0-9_]{1,40}\z/
  KEY_MAX = 40
  LABEL_MAX = 40
  POSITION_MAX = 100_000
  # Bidi embeddings and overrides (U+202A-202E), isolates (U+2066-2069), the directional marks (U+200E, U+200F) and the Arabic letter mark.
  BIDI = /[‪-‮⁦-⁩‎‏؜]/
  # The C0 and C1 control characters. The database refuses [[:cntrl:]] too; Ruby's own [[:cntrl:]] also matches format characters
  # (the zero-width joiner inside an emoji), which a label may hold.
  CONTROL = /[\u0000-\u001F\u007F-\u009F]/

  included do
    normalizes :label, with: ->(label) { label.to_s.scrub("").unicode_normalize(:nfc).gsub(BIDI, "").squish }

    validates :key, format: { with: KEY_FORMAT, message: "can only use lowercase letters, numbers and underscores (up to #{KEY_MAX})" }
    validates :label, presence: true, length: { maximum: LABEL_MAX }
    validates :position, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: POSITION_MAX }
    validate :label_has_no_control_characters
  end

  private

  def label_has_no_control_characters
    errors.add(:label, "can't have control characters") if label.to_s.match?(CONTROL)
  end
end
