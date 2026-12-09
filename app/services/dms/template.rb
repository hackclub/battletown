require "cgi"

module Dms
  # Fills {name} placeholders. Returns nil when the text names a variable that has no value (nil or missing), so a variant that cannot be filled in
  # is never sent half empty. An empty string is a value.
  #
  # Escaping, by `escape:`
  # - :slack (the default, for message text): & < > in the inserted values become &amp; &lt; &gt;, so a project name can never open a mention or a link.
  #   The template itself is the author's own Slack text and is left as written.
  # - :url (for a link): values are percent-encoded, except a variable whose name ends in _url, which the code supplied whole (a signed address) and is
  #   inserted as it is. A link template starts with a fixed host or with such a variable.
  # - :none: values as plain text (button labels, button values).
  module Template
    PLACEHOLDER = /\{(\w+)\}/

    module_function

    def variables(text) = text.to_s.scan(PLACEHOLDER).flatten.uniq

    def render(text, vars, escape: :slack)
      values = (vars || {}).to_h.transform_keys(&:to_s)
      return nil if variables(text).any? { |name| values[name].nil? }

      text.to_s.gsub(PLACEHOLDER) { escaped(Regexp.last_match(1), values.fetch(Regexp.last_match(1)).to_s, escape) }
    end

    def escaped(name, value, mode)
      case mode
      when :slack then value.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")
      when :url then name.end_with?("_url") ? value : CGI.escape(value)
      else value
      end
    end
    private_class_method :escaped
  end
end
