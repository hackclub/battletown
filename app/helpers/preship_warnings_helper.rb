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
      # Double dipping always shows when it warns: a card replaces the form for a game on Cupid (it blocks), a note or warning under "Coding time" for the rest.
      Ships::Warnings::Live.call(project, only: keys).select do |key, result|
        key == "repo_no_project_files" ? Ships::Warnings::Live.blocking?(result) : result.warn?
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

  # The dashboard's AI badge text (never a percentage: Armand's ruling) and the card under it.
  def preship_ai_badge(_result) = "AI warning"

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

  # The blocking card (a game listed on Cupid). Cupid pays for the same Hackatime hours, and its page says "listed" once the game was submitted there, so that is all it says.
  def preship_double_copy(_result = nil)
    "This game is listed on Cupid, which pays for the same Hackatime hours. Hours only count for one program."
  end

  # The note or warning under "Coding time" for the kinds that never block: [kind, text], kind :note (information) or :warning, or nil when there is nothing to say.
  #   link, approved, the floor on: Ships::DoubleClaimFloor cuts this project's time to what came AFTER the other program's approval day (it counts from the next day, DAYS_AFTER_CUTOFF),
  #     after the ship is sent. The window above does not show that cut until then, so the note says how much is left, worked out the same way.
  #   link, not approved yet (or the floor off): nothing is cut, the reviewer checks (Ships::ApprovalBlockers double_claim).
  #   name: the same person and a record that names the Hackatime project. Nothing is cut either; the reviewer reads the dates.
  def preship_double_note(result, project, window)
    facts = result.facts
    program = facts[:program].presence || "another program"
    case facts[:kind]
    when "link"
      date = (Date.iso8601(facts[:approved_on]) if facts[:approved] && facts[:approved_on])
      if date && HackatimeNameFloor.enabled? && HackatimeNameFloor.table_ready?
        [ :note, "You shipped this project to #{program} on #{Ships::DoubleClaimFloor.short_date(date)}, so only time you coded after that counts here.#{preship_floor_left(project, window, date)}" ]
      else
        [ :warning, "#{program} has this project too. A reviewer will check that no time was counted twice." ]
      end
    when "name"
      [ :warning, "A #{program} record from you names this Hackatime project. A reviewer will check the dates. If the same time was counted there, they can reject this ship." ]
    when "cupid_hours"
      [ :warning, "Cupid shows approved hours on this game. A reviewer will check that the same time wasn't counted there." ]
    end
  end

  # " That leaves about 2 of the 6 hours above." from the window as the cut will leave it (read only: nothing is written), "" when the cut takes nothing off the window shown.
  def preship_floor_left(project, window, date)
    names = Array(window.hackatime_projects)
    floors = HackatimeNameFloor.counts_from(project.user_id, names, force: true)
    names.each { |name| floors[name] = [ floors[name], date + HackatimeNameFloor::DAYS_AFTER_CUTOFF ].compact.max }
    left = Ships::Window.call(project, floors: floors).seconds
    return "" if left >= window.seconds
    return " That leaves no time yet, so code some more before you ship." if left <= 0

    " That leaves about #{preship_hours(left / 3600.0)} of the #{preship_hours(window.seconds / 3600.0)} above."
  end
end
