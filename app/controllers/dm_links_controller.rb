# The tracked links in an engine DM (Dms): GET /m/:token?b=<n> counts the click and redirects to the button's real address. No sign-in: the token (a DmSend's
# random token) is the credential, and all it can do is count a click.
#
# - The redirect only ever goes to the http(s) address built from the variant's own button template (Dms::Content.link_target), or with ?k=<n> from the
#   n-th button with a url in the variant's pasted Block Kit (Dms::Content.block_link_target); a bad or missing number goes to the dashboard. Slack's
#   link-preview robot is not counted as a person.
# - An unknown token is a plain 404.
# - The token is in the address: keep it out of caches, referrers and search engines. Slack's in-app browser is not a "modern browser" by the app's check.
class DmLinksController < ApplicationController
  before_action :private_response

  def show
    dm_send = DmSend.find_by(token: params[:token])
    return head :not_found unless dm_send

    count_click(dm_send) unless link_preview?
    target = if params[:k].present?
      Dms::Content.block_link_target(dm_send, Integer(params[:k], exception: false))
    else
      Dms::Content.link_target(dm_send, Integer(params[:b], exception: false))
    end
    redirect_to target || Notifications::Links.dashboard, allow_other_host: true
  end

  private

  def skip_browser_check? = true

  def count_click(dm_send)
    DmSend.where(id: dm_send.id).update_all("clicks = clicks + 1, clicked_at = COALESCE(clicked_at, CURRENT_TIMESTAMP)")
  end

  def link_preview? = request.user_agent.to_s.match?(/slackbot|slack-imgproxy|bot\b|crawler|preview/i)

  def private_response
    response.headers["Cache-Control"] = "no-store"
    response.headers["Referrer-Policy"] = "no-referrer"
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
  end
end
