# One wording of a DmMessage. `body` is Slack text with {variable} placeholders (Dms::Template); `buttons` is an array of
#   { "label", "kind" => "link", "url_template", "style" }   a link: sent as a tracked address (/m/:token?b=<position>) that redirects
#   { "label", "kind" => "action", "action_id", "value_template", "style" }   an in-Slack button (Dms::ButtonHandler answers it)
# A button may also carry "optional" => true: when a {variable} it needs has no value it is left out of the message instead of making the whole variant
# unrenderable (a list of candidates that may hold one, two or three entries).
# `blocks` is Block Kit pasted from Slack's Block Kit Builder (Dms::BlockKit), or nil for the plain way above. When it is set it IS the message (the text
# section is not sent) and `body` is only the notification text Slack shows in the push and the sidebar, so `body` is still required. The variant's
# `buttons` and GIF still come after the blocks. A delight with blocks never rides along as the first line of another message (Pacing::Folding): it goes alone.
# `weight` is its share of the split between the active variants.
class DmVariant < ApplicationRecord
  BODY_MAX = 2900 # Slack allows 3000 characters in a section
  LABEL_MAX = 75 # Slack's button text limit
  MAX_BUTTONS = 4 # plus the always-present "Stop these messages"
  BUTTON_KINDS = %w[link action].freeze
  STYLES = %w[primary danger].freeze
  ACTION_FORMAT = /\A[a-z][a-z0-9_]{0,39}\z/
  NO_WORDS = "is needed: the Block Kit has no words to take the notification text from".freeze

  belongs_to :dm_message, inverse_of: :variants
  has_many :sends, class_name: "DmSend", dependent: nil

  before_validation { self.buttons = [] if buttons.nil? }
  before_validation { self.gifs = [] if gifs.nil? }

  validates :label, presence: true, length: { maximum: 60 }, uniqueness: { scope: :dm_message_id }
  validates :body, presence: true, unless: -> { blocks.present? }
  validates :body, length: { maximum: BODY_MAX }
  validates :weight, numericality: { only_integer: true, greater_than_or_equal_to: 1 }
  validates :active, inclusion: { in: [ true, false ] }
  validate :buttons_are_well_formed
  validate :gifs_are_well_formed
  validate :blocks_are_well_formed

  # Why the pasted Block Kit could not be read (Dms::BlockKit.parse), or nil.
  attr_reader :blocks_error

  def self.human_attribute_name(attribute, options = {})
    { "blocks" => "Block Kit", "body" => "Message text" }.fetch(attribute.to_s) { super }
  end

  # The text, buttons and Block Kit are only usable when every {variable} they mention has a value.
  def renderable?(vars)
    !Dms::Template.render(body, vars).nil? && buttons.all? { |button| button_renderable?(button, vars) } && (blocks.blank? || !Dms::BlockKit.render(blocks, vars).nil?)
  end

  # The Block Kit box on the admin form. Setting it reads the JSON into `blocks` (nil when blank or unreadable, with the reason kept for validation); reading
  # it gives back exactly what was typed, so a mistake can be fixed rather than retyped.
  def blocks_json=(text)
    @blocks_json = text.to_s
    self.blocks, @blocks_error = Dms::BlockKit.parse(@blocks_json)
  end

  def blocks_json
    return @blocks_json unless @blocks_json.nil?

    blocks.nil? ? "" : JSON.pretty_generate(blocks)
  end

  private

  def blocks_are_well_formed
    return errors.add(:blocks, "could not be read. #{blocks_error}") if blocks_error
    return if blocks.nil?

    errors.add(:body, NO_WORDS) if blocks.present? && body.blank?
    Dms::BlockKit.problems(blocks, key: dm_message&.key).each { |problem| errors.add(:blocks, problem) }
  end

  # `gifs` is the pool one picture is drawn from per send: [{ "url" => "https://...", "alt" => "what it shows" }]. Slack fetches the url itself.
  def gifs_are_well_formed
    return errors.add(:gifs, "must be a list") unless gifs.is_a?(Array)

    ok = gifs.all? { |gif| gif.is_a?(Hash) && gif["url"].to_s.start_with?("https://") && gif["alt"].present? }
    errors.add(:gifs, "must each have an https url and an alt text") unless ok
  end

  def button_renderable?(button, vars)
    return true if button["optional"] == true

    field = button["kind"] == "link" ? "url_template" : "value_template"
    button[field].blank? || !Dms::Template.render(button[field], vars, escape: :none).nil?
  end

  def buttons_are_well_formed
    list = buttons
    return errors.add(:buttons, "must be a list") unless list.is_a?(Array)
    return errors.add(:buttons, "can have at most #{MAX_BUTTONS}") if list.size > MAX_BUTTONS
    return errors.add(:buttons, "must each be an object") unless list.all?(Hash)

    list.each_with_index { |button, index| button_errors(button, index + 1).each { |message| errors.add(:buttons, message) } }
    actions = list.select { |button| button["kind"] == "action" }.map { |button| button["action_id"] }
    errors.add(:buttons, "need a different action_id each") if actions.uniq.size != actions.size
  end

  def button_errors(button, position)
    problems = []
    problems << "button #{position}: label must be 1 to #{LABEL_MAX} characters" unless button["label"].is_a?(String) && button["label"].length.between?(1, LABEL_MAX)
    problems << "button #{position}: kind must be link or action" unless BUTTON_KINDS.include?(button["kind"])
    problems << "button #{position}: style must be primary or danger" unless button["style"].nil? || STYLES.include?(button["style"])
    if button["kind"] == "link" && !button["url_template"].to_s.match?(%r{\A(https?://|\{)})
      problems << "button #{position}: url_template must start with https:// or a {variable}"
    elsif button["kind"] == "action" && !button["action_id"].to_s.match?(ACTION_FORMAT)
      problems << "button #{position}: action_id must be lower case letters, digits and underscores"
    end
    problems
  end
end
