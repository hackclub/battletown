# Answer "is this Hackatime project yours?". Scoped to the current user's projects, so others' ids are a 404.
class LinkSuggestionsController < ApplicationController
  before_action :require_login, :require_onboarded
  before_action :set_suggestion

  def accept
    link = Projects::LinkSuggestions.accept!(@suggestion)
    answered(notice: "Linked #{link.hackatime_project} to #{@project.name}.")
  rescue Projects::LinkSuggestions::NotPending
    answered(notice: "You already answered that one.")
  rescue ActiveRecord::RecordInvalid
    answered(alert: "#{@suggestion.hackatime_project} is already linked to one of your projects.")
  end

  def decline
    Projects::LinkSuggestions.decline!(@suggestion)
    answered(notice: "Okay, we won't ask about #{@suggestion.hackatime_project} again.")
  rescue Projects::LinkSuggestions::NotPending
    answered(notice: "You already answered that one.")
  end

  private

  # Answered inside the Hackatime pop-up (a Turbo Frame request): the dashboard itself, with the message as a toast (an address that opens the pop-up would hide it).
  # Anywhere else (the project's edit page) it goes back to the page it was asked on.
  def answered(**message)
    return redirect_to(dashboard_path, **message, status: :see_other) if turbo_frame_request?

    redirect_back_or_to dashboard_path, **message, status: :see_other
  end

  def set_suggestion
    @project = current_user.projects.find(params[:project_id])
    @suggestion = @project.link_suggestions.find(params[:id])
  end
end
