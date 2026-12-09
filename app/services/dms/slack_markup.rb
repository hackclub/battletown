require "cgi"

module Dms
  # Slack's own text format (mrkdwn) as safe HTML, for the admin preview only: *bold*, _italic_, ~strike~, `code`, <https://link|label>, and the three escapes
  # (&amp; &lt; &gt;). Everything is HTML-escaped first, so nothing a player typed can add markup to the admin page.
  module SlackMarkup
    module_function

    def to_html(text)
      html = ERB::Util.html_escape(CGI.unescapeHTML(text.to_s))
      html = html.gsub(%r{&lt;(https?://[^|&\s]+)\|([^&]+?)&gt;}) { %(<a href="#{Regexp.last_match(1)}" rel="noreferrer noopener">#{Regexp.last_match(2)}</a>) }
      html = html.gsub(%r{&lt;(https?://[^&\s]+)&gt;}) { %(<a href="#{Regexp.last_match(1)}" rel="noreferrer noopener">#{Regexp.last_match(1)}</a>) }
      html = html.gsub(/`([^`\n]+)`/) { "<code>#{Regexp.last_match(1)}</code>" }
      html = html.gsub(/(?<![\w*])\*([^*\n]+)\*(?![\w*])/) { "<strong>#{Regexp.last_match(1)}</strong>" }
      html = html.gsub(/(?<![\w_])_([^_\n]+)_(?![\w_])/) { "<em>#{Regexp.last_match(1)}</em>" }
      html = html.gsub(/(?<![\w~])~([^~\n]+)~(?![\w~])/) { "<s>#{Regexp.last_match(1)}</s>" }
      html.gsub("\n", "<br>").html_safe
    end
  end
end
