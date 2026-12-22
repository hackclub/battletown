# The one Settings page (GET /settings): Notifications and Profile, each a section with its own anchor. A plain page (no
# JavaScript needed). Signed in and onboarded only; it only ever reads and changes the signed-in person's own choices (there is no
# user id in any request). The notification switches are saved by Settings::NotificationsController (PATCH /settings/notifications)
# and the profile by #update_profile below; each goes back to its own section of this page. (Hackatime is connected from the dashboard,
# not here.)
#
# The gear menu on the dashboard and the Armoury opens the same sections as a pop-up instead (layouts/_account_menu, settings/_dialog): a
# Turbo Frame request for it gets the frame's content only, and a save from inside it draws the section again (see SettingsPage).
#
# With the Flipper flag `email` on the notifications section also holds the email switches (one per emailed kind, and "no email at
# all"); with it off nothing about email is shown.
class SettingsController < ApplicationController
  include SettingsPage

  before_action :require_login, :require_onboarded
  before_action :no_store

  def show
    load_page
  end

  # The display name, "Use my Slack name and picture" and the daily pace (the same slider as the onboarding schedule step). Every player has a profile; this only chooses what it shows. A blank name
  # goes back to the default (the Slack name, else the generated handle).
  def update_profile
    user = current_user
    user.profile_name = params[:profile_name].to_s if params.key?(:profile_name)
    pace = params.dig(:user, :pace_minutes).to_s
    user.pace_minutes = pace.to_i if pace.match?(/\A\d+\z/) && User::PACES.include?(pace.to_i)
    zone_changed = choose_time_zone(user)
    if user.save
      Notifications::Scheduler.refresh(user) if zone_changed
      save_slack_choice(user)
      refresh_stage
      track_event(:settings_saved, section: "profile")
      message = "Saved. Other players see you as #{user.public_name}."
      return render_settings_frame(saved: "profile", message: message) if settings_frame?

      redirect_to settings_path(anchor: "profile"), notice: message, status: :see_other
    else
      load_page
      render :show, status: :unprocessable_content
    end
  end

  private

  # The zone picked in the form. `time_zone_was` is what the form showed, so saving something else never turns a detected zone into a chosen one
  # (nor puts back the zone the page had before detection changed it).
  def choose_time_zone(user)
    picked = params[:time_zone].to_s
    return false if picked == params[:time_zone_was].to_s || ActiveSupport::TimeZone.all.none? { |zone| zone.name == picked }

    user.choose_time_zone(picked)
    user.time_zone_changed?
  end

  # "Use my Slack name and picture" (SlackProfiles::Choice). Never fails the save: a problem here only means the Slack copy is not updated.
  def save_slack_choice(user)
    use = params[:use_slack].to_s == "1" if params.key?(:use_slack)
    SlackProfiles::Choice.set(user, use_slack: use) if !use.nil? && use != SlackProfiles::Choice.use_slack?(user)
    SlackProfiles.refresh_later(user)
  rescue StandardError => error
    Rails.logger.warn("Settings: Slack profile choice not saved (#{error.class})")
  end

  # The boss stage caches who is fighting for 20 seconds: drop that snapshot so a changed name or picture shows at once, then push.
  # Never fails the save.
  def refresh_stage
    boss = Bosses::Live.current_boss
    Bosses::Fighters.forget_for(boss) if boss
    Bosses::Live.hours_changed
  rescue StandardError => error
    Rails.logger.warn("Settings: boss stage not refreshed (#{error.class})")
  end

  def no_store
    response.headers["Cache-Control"] = "no-store"
  end
end
