# The landing page's email box: stores the address as a lead, keeps it in the session so Hack Club Auth is prefilled with it (config/initializers/omniauth.rb),
# and carries on into the normal sign-up start. The address is never logged. An invalid one is not stored; the person simply carries on.
class SignupLeadsController < ApplicationController
  def create
    lead = SignupLead.capture(params[:email])
    session[:signup_email] = lead.email if lead
    redirect_to onboarding_path
  end
end
