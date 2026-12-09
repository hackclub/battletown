# The links in an engine DM (Dms): GET /m/:token?b=<n> counts the click and redirects to the button's real address, and /m/:token/stop is the page behind the
# always-present "Stop these messages" button. No sign-in: the token (a DmSend's random token) is the credential, and all it can do is count a click or
# switch one person's engine DMs off or back on.
#
# - GET /m/:token/stop only shows a page with a button and changes nothing, because Slack and mail scanners prefetch links. POST mutes, DELETE undoes it.
# - The click redirect only ever goes to the http(s) address built from the variant's own button template (Dms::Content.link_target); a bad or missing
#   button number goes to the dashboard. Slack's link-preview robot is not counted as a person.
# - An unknown token is a plain 404 on every action.
# - The token is in the address: keep it out of caches, referrers and search engines. Slack's in-app browser is not a "modern browser" by the app's check,
#   so none of these actions run it. The two writes keep CSRF protection: they come from the button on the stop page (which carries the form token),
#   not from a mail provider's one-click request.
class DmLinksController < ApplicationController
  before_action :private_response
  before_action :find_send

  def show
    count_click unless link_preview?
    target = Dms::Content.link_target(@dm_send, Integer(params[:b], exception: false))
    redirect_to target || Notifications::Links.dashboard, allow_other_host: true
  end

  def stop
    @state = @dm_send.user.dm_muted_at ? :done : :confirm
  end

  def mute
    user = @dm_send.user
    user.update_columns(dm_muted_at: Time.current) unless user.dm_muted_at
    @dm_send.update_columns(opted_out_at: Time.current) unless @dm_send.opted_out_at
    @state = :done
    render :stop
  end

  def unmute
    @dm_send.user.update_columns(dm_muted_at: nil)
    @dm_send.update_columns(opted_out_at: nil)
    @state = :undone
    render :stop
  end

  private

  def skip_browser_check? = true

  def find_send
    @dm_send = DmSend.find_by(token: params[:token])
    return if @dm_send

    @state = :invalid
    render :stop, status: :not_found
  end

  def count_click
    DmSend.where(id: @dm_send.id).update_all("clicks = clicks + 1, clicked_at = COALESCE(clicked_at, CURRENT_TIMESTAMP)")
  end

  def link_preview? = request.user_agent.to_s.match?(/slackbot|slack-imgproxy|bot\b|crawler|preview/i)

  def private_response
    response.headers["Cache-Control"] = "no-store"
    response.headers["Referrer-Policy"] = "no-referrer"
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
  end
end
