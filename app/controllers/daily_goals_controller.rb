# The player's own daily goal (Game::DailyGoals): GET /daily_goal/edit and PATCH /daily_goal. Opened from the dashboard streak corner's
# "Change goal" link into a pop-up (dashboard/_goal_dialog, Turbo Frame "daily_goal"); without JavaScript it is a plain page. Only ever reads and
# changes the signed-in person's own goal (no user id in any request). A change starts on the player's next local date: today's goal stays.
#
# From inside the pop-up a save draws the frame again with a "Saved" line (the pop-up stays open, and the page behind is refreshed when it closes);
# as a plain page it redirects back here with the message. The goal is personal: `daily_goal_minutes` is filtered from the logs.
class DailyGoalsController < ApplicationController
  FRAME_ID = "daily_goal".freeze

  before_action :require_login, :require_onboarded
  before_action :no_store

  def edit
    load_goal
  end

  def update
    change = Game::DailyGoals.change(current_user, params[:daily_goal_minutes])
    unless change.ok
      @error = change.error
      load_goal
      return render :edit, status: :unprocessable_content
    end

    message = "Saved. From tomorrow your goal is #{change.minutes} min a day."
    return redirect_to(edit_daily_goal_path, notice: message, status: :see_other) unless turbo_frame_request_id.to_s == FRAME_ID

    @saved_message = message
    load_goal
    render :edit
  end

  private

  def load_goal
    config = Game::Config.current
    goals = Game::DailyGoals.for(current_user, config: config)
    today = Hours::Days.today(current_user)
    @config = config
    @today_minutes = goals.minutes_on(today)
    @upcoming = goals.upcoming(after: today)
    @chosen = @upcoming&.minutes || @today_minutes
  end

  def no_store
    response.headers["Cache-Control"] = "no-store"
  end
end
