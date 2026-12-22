module Ships
  # Asks the pre-ship warnings the dashboard wanted and did not have (Ships::Warnings::Live, `wait: false`), so the next render shows them from memory.
  class WarmWarningsJob < ApplicationJob
    queue_as :default

    def perform(project_id, keys)
      project = Project.find_by(id: project_id)
      return unless project && Ships::Warnings::Live.enabled?(project.user)

      Ships::Warnings::Live.warm(project, keys)
    end
  end
end
