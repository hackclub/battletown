module Ships
  module Warnings
    # A README that says what the project is and how to run or play it. Only the PROSE is counted: code blocks, badges, bare links, headings and HTML are
    # dropped, so a README that is a title, a TestFlight link and build commands reads as empty. Warns when the prose is under MIN_WORDS (16: the backtest's
    # approved ships had 17 words at the least, and a README of a few lines is all this can judge: it cannot tell whether a long one says how to play).
    # A missing README is not this detector's: the ship form already blocks Send for that.
    class ReadmeContent
      MIN_WORDS = 16

      def self.call(context) = new(context).result

      def initialize(context)
        @context = context
      end

      def result
        text = @context.source.readme
        return Warnings.unchecked("readme_content", "README could not be read") if text.nil?
        return Warnings.unchecked("readme_content", "no README (the form blocks that)") if text == :none

        words = prose_words(text)
        facts = { prose_words: words, characters: text.length, html_url: (@context.source.readme_html_url if @context.source.respond_to?(:readme_html_url)) }.compact
        words < MIN_WORDS ? Warnings.warn("readme_content", facts) : Warnings.ok("readme_content", facts)
      end

      # Words of running text: fenced and indented code, HTML tags, images and badges, link targets, bare URLs, headings, tables of rules and
      # list bullets are stripped; a [text](url) link keeps its text.
      def prose_words(text)
        body = text.to_s.gsub(/```.*?```|~~~.*?~~~/m, " ").gsub(/<!--.*?-->/m, " ").gsub(/<[^>]+>/, " ")
        body = body.gsub(/!\[[^\]]*\]\([^)]*\)/, " ").gsub(/\[!\[[^\]]*\]\([^)]*\)\]\([^)]*\)/, " ").gsub(/\[([^\]]*)\]\([^)]*\)/, '\1').gsub(%r{https?://\S+}, " ")
        lines = body.lines.reject { |line| line.match?(/\A\s*#/) || line.match?(/\A(?: {4}|\t)\S/) || line.match?(/\A[\s|:\-=*_]+\z/) }
        lines.join(" ").gsub(/[`*_>#|~\[\]()]/, " ").scan(/[[:alpha:]][[:alpha:]'’-]*/).size
      end
    end
  end
end
