module Nps
  # Prompt-window arithmetic shared by the answer, the dismissal and the Slack message: "did the person already deal with the prompt
  # that opened on this local date?"
  module Window
    module_function

    # The first instant of the person's local date `date` (UTC when their zone is blank or unknown).
    def start_of(user, date) = Hours::Days.zone(user.time_zone).local(date.year, date.month, date.day)

    # An answer for this window exists, or the person answered by any channel since the window opened.
    def answered?(user, date, state: nil)
      return true if NpsResponse.exists?(user_id: user.id, prompt_window_date: date)

      state ||= NpsState.find_by(user_id: user.id)
      state&.last_answered_at.present? && state.last_answered_at >= start_of(user, date)
    end

    # The person sent Orpheus away since the window opened (the Slack link still works once after that, but no DM goes out).
    def dismissed?(user, date, state: nil)
      state ||= NpsState.find_by(user_id: user.id)
      state&.last_dismissed_at.present? && state.last_dismissed_at >= start_of(user, date)
    end
  end
end
