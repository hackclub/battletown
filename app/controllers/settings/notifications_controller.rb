module Settings
  # Which Slack messages Battletown may send, and when the daily reminder comes. The form lives on the Settings page (SettingsController, #notifications); this saves
  # it (PATCH /settings/notifications) and sends GET /settings/notifications (old bookmarks, the links in Slack messages and email)
  # there. A plain form (no JavaScript needed). Signed in and onboarded only; it only ever changes the signed-in person's own switches
  # (there is no user id in the request). Turning the daily reminder back on queues it again right away. With the Flipper flag `email`
  # on it also saves the email switches (one per emailed kind, and "no email at all"); with it off the email parameters are ignored.
  #
  # It also saves the daily reminder's time (`coding_time`: the column the onboarding sets from "When do you usually code?", checked by
  # the same rules). A new time replaces the queued reminder at once (Notifications::Scheduler.refresh): the next one comes at the new
  # time, never straight away and never a second one on a day that already had its reminder. A refused time saves nothing.
  class NotificationsController < ApplicationController
    include SettingsPage

    before_action :require_login, :require_onboarded
    before_action :no_store

    def show
      redirect_to settings_path(anchor: "notifications")
    end

    def update
      return refuse_reminder_time unless reminder_time_ok?

      current_user.save! if current_user.changed?
      Notifications::Preferences.update!(current_user, choices)
      save_email_settings if feature?(:email)
      save_dm_switch
      reminder = Notifications::Scheduler.refresh(current_user)
      track_event(:settings_saved, section: "notifications")
      message = saved_message(reminder)
      return render_settings_frame(saved: "notifications", message: message) if settings_frame?

      redirect_to settings_path(anchor: "notifications"), notice: message, status: :see_other
    end

    private

    # Puts the posted reminder time on the user (not saved yet) and checks it with the onboarding schedule step's rules: the User
    # validations, and an empty time is "blank" (OnboardingsController::REQUIRED), not a format error. A form without the field changes
    # nothing. The form has one time for every day, so a new time also drops any old different-time-per-day (onboarding no longer offers them).
    def reminder_time_ok?
      return true unless params.key?(:coding_time)

      user = current_user
      time = params[:coding_time].is_a?(String) ? params[:coding_time].strip : ""
      return true if time == user.coding_time

      @reminder_time_changed = true
      user.coding_time = time
      user.coding_times = {}
      return true if user.valid?

      user.errors.delete(:coding_time) if time.empty?
      user.errors.add(:coding_time, :blank) if time.empty?
      false
    end

    # The section again, with the error, the typed time and the switches as they were posted. Nothing is saved. The frame and the page
    # both render settings/show (it picks the frame or the page).
    def refuse_reminder_time
      @reminder_errors = current_user.errors.objects.dup
      @reminder_time = current_user.coding_time
      current_user.restore_attributes
      current_user.errors.clear
      load_page
      keep_posted_switches
      render "settings/show", status: :unprocessable_content
    end

    def keep_posted_switches
      @settings = @settings.merge(posted_switches(choices).slice(*@settings.keys))
      return unless @email_settings

      raw = params[:email_preferences]
      @email_settings = @email_settings.merge(posted_switches(raw.permit(*Notifications::Email::KINDS).to_h).slice(*@email_settings.keys)) if raw.is_a?(ActionController::Parameters)
      @email_on = params[:email_enabled].to_s == "1" if %w[0 1].include?(params[:email_enabled].to_s)
    end

    def posted_switches(raw) = raw.to_h.select { |_, value| %w[0 1].include?(value.to_s) }.transform_values { |value| value.to_s == "1" }

    # After a new time, with a reminder queued, the "Saved" line says when it really arrives, in the player's own zone: a time
    # inside quiet hours is held by the dispatcher until they end (Notifications::QuietHours.delivery_time), so that is the day and
    # time named.
    def saved_message(reminder)
      zone = ActiveSupport::TimeZone[current_user.time_zone.to_s]
      return "Saved. Your message settings are up to date." unless @reminder_time_changed && reminder&.pending? && zone

      local = Notifications::QuietHours.delivery_time(reminder.scheduled_for, zone).in_time_zone(zone)
      "Saved. Your next daily reminder is on #{local.strftime('%A, %B %-d')} at #{helpers.coding_time_text(local.strftime('%H:%M'))}."
    end

    # The "Battletown DMs" switch: one switch for every engine DM (Dms). "0" stops them, "1" turns them back on; anything else changes nothing.
    def save_dm_switch
      case params[:dms_enabled].to_s
      when "0" then current_user.mute_dms!
      when "1" then current_user.unmute_dms!
      end
      case params[:dms_critical_only].to_s
      when "1" then current_user.update_columns(dm_critical_only_at: current_user.dm_critical_only_at || Time.current)
      when "0" then current_user.update_columns(dm_critical_only_at: nil)
      end
    end

    # { kind => "0" | "1" }; anything else in the request is dropped.
    def choices
      raw = params[:preferences]
      return {} unless raw.is_a?(ActionController::Parameters)

      raw.permit(*Notifications::Preferences.visible_kinds).to_h
    end

    # The per-kind email switches, then the global one ("0" unsubscribes, "1" turns email back on and rotates the
    # unsubscribe nonce, which retires every link in earlier emails).
    def save_email_settings
      raw = params[:email_preferences]
      if raw.is_a?(ActionController::Parameters)
        Notifications::Preferences.update!(current_user, raw.permit(*Notifications::Email::KINDS).to_h, Notifications::Preferences::EMAIL)
      end
      case params[:email_enabled].to_s
      when "0" then Notifications::Email::Subscription.unsubscribe!(current_user)
      when "1" then Notifications::Email::Subscription.resubscribe!(current_user)
      end
    end

    def no_store
      response.headers["Cache-Control"] = "no-store"
    end
  end
end
