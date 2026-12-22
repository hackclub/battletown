# The words and the small lookups of the pre-ship warnings (flag `preship_warnings`, Ships::Warnings::Live): what each warning says, in Armand's wording, from the facts a
# detector found. The pieces are drawn by app/views/preship_warnings.
module PreshipWarningsHelper
  GO = "Commit and push as you work, about once an hour.".freeze
  AI_ENDING = "More than a third and the project gets rejected, and a rejected project can't be shipped again. Code the rest yourself or start a different project.".freeze
  RELEASE = "Put what people need to run it in a GitHub release on your repo and link that release. If it's a website, put it online (GitHub Pages works) and link that.".freeze

  # { key => Result } of the ones that warn on the ship form (and, for a blocking one, with evidence that blocks). Empty with the flag off. Asked once per request.
  def preship_form(project)
    return @preship_form if defined?(@preship_form)

    keys = %w[readme_content playable_not_build repo_no_project_files double_dip]
    @preship_form = if Ships::Warnings::Live.enabled?(current_user)
      Ships::Warnings::Live.call(project, only: keys).select do |key, result|
        Ships::Warnings::Live::BLOCKING.include?(key) ? Ships::Warnings::Live.blocking?(result) : result.warn?
      end
    else
      {}
    end
  end

  def preship_hours(hours)
    rounded = number_with_precision(hours.to_f, precision: 1, strip_insignificant_zeros: true)
    "#{rounded} #{rounded == "1" ? "hour" : "hours"}"
  end

  # The dashboard's commit step (the line under "Commit and push").
  def preship_commit_copy(result)
    facts = result.facts
    coded = preship_hours(facts[:hours])
    case facts[:reason]
    when "no_commits" then "You've coded #{coded} and made no commit yet. #{GO}"
    when "one_commit" then "You've coded #{coded} and made one commit. #{GO}"
    when "burst" then "You've coded #{coded}, but your commits came all at once. #{GO}"
    when "too_few" then "You've coded #{coded} and made #{pluralize(facts[:commits].to_i, "commit")}. #{GO}"
    else "Most of your #{coded} came on days with no commit. #{GO}"
    end
  end

  # The dashboard's AI badge text ("28% AI") and the card under it.
  def preship_ai_badge(result) = result.facts[:hackatime_share] ? "#{(result.facts[:hackatime_share].to_f * 100).round}% AI" : "AI"

  def preship_ai_copy(result, coded_seconds)
    if result.facts[:hackatime_share]
      "Hackatime shows #{preship_hours(result.facts[:ai_hours])} of your #{preship_hours(coded_seconds.to_f / 3600)} as AI coding. #{AI_ENDING}"
    else
      "Your commit messages say an AI tool wrote some of your code. #{AI_ENDING}"
    end
  end

  def preship_readme_copy = "Your README is only a few lines. Say what your project is and how to run or play it."

  # Where "Edit it on GitHub" goes: the README's own page as GitHub reports it (the README API's html_url, .../blob/<branch>/<file>) turned into its edit page.
  # Nil when GitHub did not say, or the address is not a github.com blob page: the link is then left out rather than guessed.
  def preship_readme_edit_url(result)
    url = result.facts[:html_url].to_s
    url.sub("/blob/", "/edit/") if url.match?(%r{\Ahttps://github\.com/[^/]+/[^/]+/blob/[^?#]+\z})
  end

  def preship_playable_copy(result)
    case result.facts[:kind]
    when "code_editor" then "Your playable link opens your code in an editor. #{RELEASE}"
    when "release_missing" then "Your playable link is a GitHub release that doesn't exist. #{RELEASE}"
    when "release_no_build" then "Your playable link is a GitHub release with no build in it. #{RELEASE}"
    else "Your playable link is a GitHub page with only code. #{RELEASE}"
    end
  end

  # [title, text] of the red alert at the top of the ship form.
  def preship_zip_copy(result)
    case result.facts[:kind]
    when "archive_only" then [ "Your repo has only a zip", "Unzip it and commit the files inside, your code and everything it needs to run, so people can open it. You can send this ship once they are there." ]
    when "godot_project_missing" then [ "Your repo is missing project.godot", "Commit project.godot with your scenes and scripts so people can open it. You can send this ship once it is there." ]
    else [ "Your repo has no project files", "Commit the real files of your project, your code and everything it needs to run, so people can open it. You can send this ship once they are there." ]
    end
  end

  def preship_double_copy(result)
    programs = Array(result.facts[:programs]).map(&:to_s).reject(&:blank?)
    where = programs.any? ? programs.to_sentence : "another program"
    "This project's Hackatime time is already counted in #{where}. Hours only count for one program, so ship time you haven't shipped anywhere else."
  end
end
