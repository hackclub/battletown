module Dms
  # One variant's copy filled in for the admin preview: the text, the buttons, and why it cannot be sent when it cannot (a {variable} with no value).
  #
  #   Dms::Preview.render(body: "Hi {name}", buttons: [...], values: { "name" => "Sam" }, known: %w[name prize])
  #
  # `known` is the list of variables the message offers; a {variable} outside it is a typo or something the trigger will never pass, so it is reported as
  # unknown rather than just missing.
  class Preview
    Button = Struct.new(:label, :kind, :target, :style, keyword_init: true)

    attr_reader :text, :buttons, :missing, :unknown

    def self.render(body:, buttons:, values:, known:) = new(body, buttons, values, known)

    def initialize(body, buttons, values, known)
      values = (values || {}).to_h.transform_keys(&:to_s)
      buttons = Array(buttons).select { |button| button.is_a?(Hash) }
      used = (Template.variables(body) + buttons.flat_map { |button| button_templates(button).flat_map { |template| Template.variables(template) } }).uniq
      @unknown = used - known
      @missing = (used & known).select { |name| values[name].nil? }
      @text = Template.render(body, values)
      @buttons = buttons.map { |button| build_button(button, values) }
    end

    def renderable? = missing.empty? && unknown.empty? && !text.nil?

    # In words, one line per problem, for the card under the message.
    def problems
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
