module Ships
  # A reviewer's to-do is plain text, with no markup: one line, or a few lines when the reviewer broke it (a "\n" between them). Where it is shown, links are made from the text itself: the phrase "Hack Club Auth" goes to
  # the page where a name is edited (built from the sign-in service's address), and a bare http or https address goes to itself, labeled with its host. Only
  # http and https addresses count; everything else is text.
  module TodoText
    KNOWN = { "Hack Club Auth" => -> { "#{Rails.configuration.x.hca.issuer}/identity/edit" } }.freeze
    LINK = %r{(https?://[^\s()<>\[\]]+)|(#{KNOWN.keys.map { |phrase| Regexp.escape(phrase) }.join("|")})}

    # The line as pieces: a String for text, [label, url] for a link.
    def self.parts(text)
      text = text.to_s
      pieces = []
      position = 0
      text.scan(LINK) do
        match = Regexp.last_match
        pieces << text[position...match.begin(0)] if match.begin(0) > position
        pieces << (match[1] ? [ host(match[1]), match[1] ] : [ match[2], KNOWN.fetch(match[2]).call ])
        position = match.end(0)
      end
      pieces << text[position..] if position < text.length
      pieces
    end

    # The line with each link as "label (address)": for plain text (the text email, a chat message).
    def self.plain(text)
      parts(text).map { |piece| piece.is_a?(Array) ? "#{piece[0]} (#{piece[1]})" : piece }.join
    end

    # What two lines are compared by: trimmed, one space between words, lower case, and any old "[words](address)" markup read as its words.
    def self.key(text)
      text.to_s.gsub(/\[([^\[\]]*)\]\([^()]*\)/, '\1').squish.downcase
    end

    # The lines, each once (the first of any that read the same), blanks dropped.
    def self.unique(lines)
      lines.reject { |line| line.to_s.strip.empty? }.uniq { |line| key(line) }
    end

    def self.host(url)
      URI.parse(url).host.presence || url
    rescue URI::InvalidURIError
      url
    end
  end
end
