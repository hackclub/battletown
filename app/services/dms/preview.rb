module Dms
  # One variant's copy filled in for the admin preview: the text, the buttons, the pasted Block Kit, and why it cannot be sent when it cannot (a {variable}
  # with no value, Block Kit that cannot be read or used).
  #
  #   Dms::Preview.render(body: "Hi {name}", buttons: [...], values: { "name" => "Sam" }, known: %w[name prize], blocks: nil, blocks_error: nil)
  #
  # `known` is the list of variables the message offers; a {variable} outside it is a typo or something the trigger will never pass, so it is reported as
  # unknown rather than just missing. `blocks` is the parsed Block Kit (Dms::BlockKit.parse) and `blocks_error` the reason it could not be parsed; `key` is the
  # message's (which pasted buttons Dms::ButtonHandler answers). With Block Kit, `text` is the notification text, taken from the blocks when `body` is empty,
  # as saving does.
  class Preview
    Button = Struct.new(:label, :kind, :target, :style, keyword_init: true)

    attr_reader :text, :buttons, :blocks, :missing, :unknown

    def self.render(body:, buttons:, values:, known:, blocks: nil, blocks_error: nil, key: nil) = new(body, buttons, values, known, blocks, blocks_error, key)

    def initialize(body, buttons, values, known, blocks, blocks_error, key)
      values = (values || {}).to_h.transform_keys(&:to_s)
      buttons = Array(buttons).select { |button| button.is_a?(Hash) }
      blocks = nil unless blocks.is_a?(Array) && blocks.any?
      body = BlockKit.fallback_text(blocks) if blocks && body.to_s.strip.empty?
      used = (Template.variables(body) + buttons.flat_map { |button| button_templates(button).flat_map { |template| Template.variables(template) } } +
              (blocks ? BlockKit.variables(blocks) : [])).uniq
      @unknown = used - known
      @missing = (used & known).select { |name| values[name].nil? }
      @text = Template.render(body, values)
      @buttons = buttons.map { |button| build_button(button, values) }
      @blocks = blocks && (BlockKit.render(blocks, values) || blocks)
      @block_problems = blocks_error ? [ "Block Kit could not be read. #{blocks_error}" ] : BlockKit.problems(blocks || [], key: key).map { |problem| "Block Kit #{problem}." }
      @block_problems.unshift("Message text #{DmVariant::NO_WORDS}.") if blocks && body.to_s.strip.empty?
    end

    def renderable? = missing.empty? && unknown.empty? && !text.nil? && @block_problems.empty?

    # In words, one line per problem, for the card under the message.
    def problems
      @block_problems +
        unknown.map { |name| "{#{name}} is not a variable this message has." } +
        missing.map { |name| "{#{name}} has no value for this player, so this wording would not be sent to them." }
    end

    private

    def button_templates(button) = [ button["label"], button["url_template"], button["value_template"] ].compact

    def build_button(button, values)
      label = Template.render(button["label"].to_s, values, escape: :none) || button["label"].to_s
      target = if button["kind"] == "link"
        Template.render(button["url_template"].to_s, values, escape: :url) || button["url_template"].to_s
      else
        "in-Slack action #{button['action_id']}"
      end
      Button.new(label: label, kind: button["kind"], target: target, style: button["style"])
    end
  end
end
