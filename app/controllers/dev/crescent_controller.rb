# Development-only MOCKUPS of the Crescent import flow (people from another Hack Club YSWS keep building in Battle Town).
# Every screen is a real view with hard-coded fake data: nothing is read from Airtable and nothing is saved. Outside development
# every request is a 404. The real import (matching by email in the Unified YSWS base, the one-time coin bonus) is not built.
module Dev
  class CrescentController < ApplicationController
    before_action :require_development!
    before_action :sign_out_mock, only: %i[landing]
    before_action :sign_in_mock_person, except: %i[index landing]
    helper_method :subject, :answers, :hackatime_required?, :crescent_ships, :bonus_text, :ysws_name

    # One fake person with three Crescent ships, newest first. Titles are derived from the repo name (the base has no title).
    Ship = Data.define(:name, :repo, :demo, :description, :approved_on, :hours)
    SHIPS = [
      Ship.new(name: "Pixel Garden", repo: "github.com/mira-k/pixel-garden", demo: "pixel-garden.vercel.app",
               description: "A cozy browser game where you plant pixel flowers, water them every day and trade seeds with friends. Built with plain JavaScript and canvas, with a save system and 40 flowers to unlock.",
               approved_on: Date.new(2026, 11, 20), hours: 14.5),
      Ship.new(name: "Tide Notes", repo: "github.com/mira-k/tide-notes", demo: "tide-notes.netlify.app",
               description: "A tiny notes app that groups your thoughts by the tide: morning, noon and night. Syncs to your own GitHub gist so nothing is stored on a server.",
               approved_on: Date.new(2026, 11, 2), hours: 9.0),
      Ship.new(name: "Moon Clock", repo: "github.com/mira-k/moon-clock", demo: "mira-k.github.io/moon-clock",
               description: "A desk clock for a small screen that shows the time, the moon phase and your next three calendar events. Written in Python for a Raspberry Pi.",
               approved_on: Date.new(2026, 10, 14), hours: 6.5)
    ].freeze

    def index; end

    def landing
      @crescent = true
      @prizes = Prize.paid
      @onboarded_fighters = nil
      render "landing/show"
    end

    def questions; end
    def pledge; end
    def account; end

    # The pledge button posts here. On the Crescent path they are already signed in, so it only accepts the rules and goes on to the bonus; on the normal path it goes on to the Hackatime step.
    def sign_pledge = redirect_to(params[:next] == "account" ? dev_crescent_account_path : dev_crescent_bonus_path)

    # The Hackatime step's button stands in for the real one and lands on the dashboard.
    def continue_account = redirect_to(dev_crescent_dashboard_path)

    def projects; end
    def pick; end
    def bonus; end
    def single = (params[:ships] = "1"; render(:projects))
    def past_work; end
    def unmatched = (@help = true; render(:questions))
    def admin; end

    # The real dashboard, signed in as the mock person (their imported project is active), with the welcome toast.
    def dashboard
      redirect_to dashboard_path, notice: "Pixel Garden is your project. Welcome to Battle Town."
    end

    private

    def crescent_ships = params[:ships] == "1" ? SHIPS.first(1) : SHIPS
    def ysws_name = Rails.application.config_for(:game).dig(:crescent, :ysws_name)
    def bonus_text
      coins = Rails.application.config_for(:game).dig(:crescent, :import_bonus_coins)
      coins ? "+#{coins}" : "+X"
    end

    def require_development! = (raise ActionController::RoutingError, "Not Found" unless Rails.env.development?)

    def subject = @subject ||= (current_user || OnboardingDraft.new(session))
    def answers = @answers ||= Onboarding::Answers.new(session, subject)
    def hackatime_required? = Rails.configuration.x.hackatime.required

    # Before the pledge nobody is signed in (the real flow only learns the email at the pledge).
    def sign_out_mock
      session.delete(:user_id)
      @current_user = nil
    end

    # A made-up signed-in person (development database only), so the real frame, dashboard and menus draw as they would.
    def sign_in_mock_person
      return if current_user&.hca_uid == "dev-crescent"

      claims = { "sub" => "dev-crescent", "name" => "Mira K", "email" => "mira@example.com", "verification_status" => "verified", "ysws_eligible" => true }
      user = User.from_hca_claims!(claims, referral_source: nil, draft: OnboardingDraft.new(session))
      prize = Prize.paid.first
      user.update!(prize_key: prize&.key, time_zone: "Eastern Time (US & Canada)", coding_time: "18:00", pace_minutes: 60, onboarded_at: user.onboarded_at || Time.current)
      user.projects.create!(name: "Pixel Garden", kind: "game", active: true, repo_url: "https://github.com/mira-k/pixel-garden", demo_url: "https://pixel-garden.vercel.app") if user.projects.none?
      sign_in(user)
    end
  end
end
