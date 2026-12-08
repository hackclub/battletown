module Ships
  # A reviewer's to-do is one plain line of text. A link in it is written "[Hack Club Auth](https://auth.hackclub.com/identity/edit)": the words in the
  # brackets are what the player sees, the web address is where they go. A bare https address in the text is a link too, labeled with its host. Only http
  # and https addresses count; everything else is text.
  module TodoText
    LINK = %r{\[([^\[\]]{1,80})\]\((https?://[^\s()<>\[\]]+)\)|(https?://[^\s()<>\[\]]+)}

    # The line as pieces: a String for text, [label, url] for a link.
    def self.parts(text)
      text = text.to_s
      pieces = []
      position = 0
      text.scan(LINK) do
        match = Regexp.last_match
        pieces << text[position...match.begin(0)] if match.begin(0) > position
        pieces << (match[2] ? [ match[1].strip, match[2] ] : [ host(match[3]), match[3] ])
        position = match.end(0)
      end
      pieces << text[position..] if position < text.length
      pieces
    end

    # The line with each link as "label (address)": for plain text (the text email, a chat message).
    def self.plain(text)
      parts(text).map { |piece| piece.is_a?(Array) ? "#{piece[0]} (#{piece[1]})" : piece }.join
    end

    # The line with each link as just its words (no address): for a question or a label, where the address would only be noise.
    def self.words(text)
      parts(text).map { |piece| piece.is_a?(Array) ? piece[0] : piece }.join
    end

    def self.host(url)
      URI.parse(url).host.presence || url
    rescue URI::InvalidURIError
      url
    end
  end
end
