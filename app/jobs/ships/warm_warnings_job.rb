module Ships
  # Asks the pre-ship warnings the dashboard wanted and did not have (Ships::Warnings::Live, `wait: false`), so the next render shows them from memory.
  class WarmWarningsJob < ApplicationJob
    queue_as :default

    def perform(project_id, keys)
      project = Project.find_by(id: project_id)
      return unless project

      # Only what this player's flags allow: with just `preship_ai_warning` on, nothing but ai_share is ever asked.
      allowed = Array(keys).map(&:to_s) & Ships::Warnings::Live.dashboard_keys(project.user)
      Ships::Warnings::Live.warm(project, allowed) if allowed.any?
    end
  end
end
