# MOCK ONLY (branch mock/preship-warnings, never merged): draws one option of the pre-ship warnings inside the real pages, picked by ?mock=<warning>-<a|b|c>,
# development only. See app/views/warning_mocks.
module WarningMockHelper
  def warning_mock = (Rails.env.development? ? params[:mock].to_s.presence : nil)

  def mock?(*keys) = keys.include?(warning_mock)

  def mock_warning = warning_mock.to_s.split("-").first

  # The draft copy, in Armand's wording (sentence case on the first word). The numbers are made up to fit the seeded player (4.7 hours).
  def mock_copy(warning)
    case warning.to_s
    when "commits" then "Your first commit came after 4.6 of your 4.7 hours. Commit and push as you work, about once an hour."
    when "commits-early" then "You've coded 2.3 hours and made no commit yet. Commit and push as you work, about once an hour."
    when "ai" then "Hackatime shows 1.3 of your 4.7 hours as AI coding. More than a third and the project gets rejected, and a rejected project can't be shipped again. Code the rest yourself or start a different project."
    when "readme" then "Your README is only a few lines. Say what your project is and how to run or play it."
    when "playable" then "Your playable link is a GitHub page with only code. Put a build (an .exe, or a zip for Mac or Linux) in a GitHub release on your repo and link that release."
    when "zip" then "Your repo has only a zip. Unzip it and commit the real files (project.godot, scenes, scripts) so people can open it."
    when "double" then "This project's Hackatime time is already counted in Cupid. Hours only count for one program, so ship a project you haven't shipped anywhere else."
    end
  end

  def mock_docs_link = link_to("Here's how", docs_section_path("github", anchor: "commit"), target: "_blank", rel: "noopener")
end
