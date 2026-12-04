# GET /crescent: the link posted in Crescent's announcements, and the normal landing page with Crescent's logo beside ours and a "Sign in with Hack
# Club" button. It is also an attribution link: it remembers the "crescent" referral source (first touch, like /haven) and the visit is recorded
# with utm_source=crescent, utm_medium=slack, utm_campaign=crescent_continuation unless the address carries its own utm tags
# (Analytics::RequestInfo reads this controller's name). The address stays /crescent: nothing is redirected.
#
# The page only changes how the landing looks. Matching someone to their Crescent ships never depends on this link: it happens at sign-in, by email,
# whatever page they signed in from (SessionsController).
class CrescentsController < LandingController
  def show
    if (standing = YswsImport::Choice.for(current_user)) # signed in, unfinished and matched: carry on where they left off
      return redirect_to(import_destination(current_user, standing))
    end

    session[:referral_source] ||= "crescent" unless signed_in?
    track_event(:referral_link_hit, slug: "crescent")
    @crescent = true
    super
  end
end
