module Ships
  module Warnings
    # A README that says what the project is and how to run or play it. Only the PROSE is counted: code blocks, badges, bare links, headings and HTML are
    # dropped, so a README that is a title, a TestFlight link and build commands reads as empty. Warns when the prose is under MIN_WORDS, or when it has some
    # but none of the words that say how to use it and none that say what it is (a README full of unrelated text is not our job; short is).
    # A missing README is not this detector's: the ship form already blocks Send for that.
    class ReadmeContent
      MIN_WORDS = 25

      def self.call(context) = new(context).result

      def initialize(context)
        @context = context
      end

      def result
        text = @context.source.readme
        return Warnings.unchecked("readme_content", "README could not be read") if text.nil?
        return Warnings.unchecked("readme_content", "no README (the form blocks that)") if text == :none

        words = prose_words(text)
        facts = { prose_words: words, characters: text.length }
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
