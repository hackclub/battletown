module YswsImport
  # Turns the base's raw values into what Battletown shows.
  module Text
    module_function

    # "pixel-garden" in a repository link becomes "Pixel Garden"; no repo name gives the program's own fallback.
    def title_from(code_url, fallback)
      name = URI.parse(code_url.to_s.strip).path.to_s.split("/").reject(&:blank?)[1].to_s.delete_suffix(".git")
      words = name.split(/[-_.\s]+/).reject(&:blank?)
      return fallback if words.empty?

      words.map { |word| word == word.downcase ? word.capitalize : word }.join(" ").first(Project::NAME_RANGE.max)
    rescue URI::InvalidURIError
      fallback
    end

    # The description is rich text (Markdown): plain words only.
    def plain(markdown, limit: 600)
      text = ActionController::Base.helpers.strip_tags(markdown.to_s)
      text = text.gsub(/!?\[([^\]]*)\]\([^)]*\)/, '\1').gsub(/[*_`#>~]+/, " ").gsub(/\s+/, " ").strip
      text.presence&.truncate(limit, separator: " ")
    end

    def https_url(value)
      url = value.to_s.strip
      url if url.length <= Project::URL_MAX && url.match?(%r{\Ahttps://[^\s/]+\.[^\s/]+}i)
    end

    def date(value)
      Date.parse(value.to_s)
    rescue Date::Error
      nil
    end

    def hours(override, spent)
      number = [ override, spent ].map { |value| Float(value.to_s, exception: false) }.compact.first
      number&.round(2)
    end
  end
end
