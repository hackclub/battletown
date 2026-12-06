# "Set active" / "Active" on a dashboard quest row (flag `quests`): marks a quest the player means to attach to their next ship (ActiveQuest), or
# takes the mark off. The dashboard's script (quest_active_controller.js) sends it with fetch and swaps the answer's row in; without JavaScript the
# same form posts and the dashboard redraws. Only a quest that is attachable today and not already counted for the person can be set active, and at
# most `quests.max_per_ship` at once. Nothing is paid or confirmed here.
class ActiveQuestsController < ApplicationController
  before_action :require_login
  before_action { require_feature!(:quests, current_user) }

  def create
    quest = Quest.daily.without_content.find(params[:quest_id])
    board = Quests::Board.for(current_user)
    error = board.activate(quest)
    respond(board, quest, error)
  end

  def destroy
    quest = Quest.daily.without_content.find(params[:quest_id])
    ActiveQuest.where(user_id: current_user.id, quest_id: quest.id).delete_all
    respond(Quests::Board.for(current_user), quest, nil)
  end

  private

  # A fetch asks for the row's HTML (a refused change comes back as the same row with the reason); a plain form goes back to the dashboard.
  def respond(board, quest, error)
    if request.headers["X-Quest-Row"].present?
      config = Quests::Config.current
      html = render_to_string(partial: "dashboard/quest_row", locals: { item: board.item_for(quest), error: error, config: config })
      # A swap also changes the quest it dropped: its row comes back too (open again if it is from today, or an empty marker if it was held and is gone).
      if (dropped = board.replaced)
        html += if dropped.starts_on < board.today - config.attach_window_days
          %(<li hidden data-quest-row="#{dropped.id}" data-quest-gone></li>).html_safe
        else
          render_to_string(partial: "dashboard/quest_row", locals: { item: board.item_for(dropped), error: nil, config: config })
        end
      end
      render html: html.html_safe, status: (error ? :unprocessable_content : :ok)
    else
      redirect_to dashboard_path, alert: error, status: :see_other
    end
  end
end
