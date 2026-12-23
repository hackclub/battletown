module Nps
  # Who can be asked. A pure read; nothing is written here. (When a prompt is DUE is Nps::Cadence.)
  #
  # `participant?`: finished onboarding and counts as a player: not staff, not a simulated player, not a listed tester (the same rule as
  # every metric, User.analytics_included). Only participants are ever asked or pushed anywhere.
  module Eligibility
    module_function

    def participant?(user) = user.present? && user.onboarded? && !Analytics.excluded?(user)
  end
end
