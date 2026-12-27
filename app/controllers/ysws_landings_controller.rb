# GET /<program> (/crescent, /terra): the link posted in that program's announcements, and the normal landing page with the program's name (or logo)
# beside ours and a "Sign in with Hack Club" button. It is also an attribution link: it remembers the program's referral source (first touch, like
# /haven) and the visit is recorded with utm_source=<program>, utm_medium=slack, utm_campaign=<program>_continuation unless the address carries its
# own utm tags (Analytics::RequestInfo reads this controller's name). The address stays /<program>: nothing is redirected.
#
# The page only changes how the landing looks. Matching someone to their ships in the program never depends on this link: it happens at sign-in, by
# email, whatever page they signed in from (SessionsController).
class YswsLandingsController < LandingController
  def show
    @program = YswsImport::Program.find(params[:program]) or return program_dark
    if (standing = YswsImport::Choice.for(current_user)) # signed in, unfinished and matched: carry on where they left off
      return redirect_to(import_destination(current_user, standing))
    end

    session[:referral_source] ||= @program.key unless signed_in?
    track_event(:referral_link_hit, slug: @program.key)
    super
  end

  private

  # A program whose flag is off (Terra, `terra_path`) has no landing: the normal landing, with none of its name, referral source or attribution. An unknown key is still a 404.
  def program_dark
    raise ActionController::RoutingError, "Not Found" unless YswsImport::PROGRAMS.include?(params[:program].to_s)

    redirect_to root_path
  end
end
