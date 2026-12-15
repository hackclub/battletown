# The one-time notice for an automatic change of the active project (Projects::AutoSwitch): "Now on <name>, because you started coding on
# it", with a way back. `auto_switch_notice` is read by projects/_auto_switch_toast.html.erb; once a page has rendered it, the stored
# notice is cleared after the response, so it is shown once. A Turbo Frame response never shows it (the partial skips it), so it is not used up.
module AutoSwitchNotice
  extend ActiveSupport::Concern

  Notice = Data.define(:to, :from)

  included do
    helper_method :auto_switch_notice, :auto_switch_notice_shown!
    after_action :clear_shown_auto_switch_notice
  end

  # The notice for the signed-in player, or nil. `from` is nil when there is no project to go back to (gone or archived).
  def auto_switch_notice
    return @auto_switch_notice if defined?(@auto_switch_notice)

    @auto_switch_notice = build_auto_switch_notice
  end

  # The partial calls this when it actually draws the toast.
  def auto_switch_notice_shown! = (@auto_switch_notice_shown = true)

  private

  def build_auto_switch_notice
    user = current_user
    return unless user&.auto_switched_to_project_id

    to = user.projects.live.find_by(id: user.auto_switched_to_project_id)
    return user.clear_auto_switch! && nil unless to&.active?

    from = user.auto_switched_from_project_id && user.projects.live.find_by(id: user.auto_switched_from_project_id)
    Notice.new(to: to, from: from)
  end

  def clear_shown_auto_switch_notice
    current_user&.clear_auto_switch! if @auto_switch_notice_shown
  end
end
