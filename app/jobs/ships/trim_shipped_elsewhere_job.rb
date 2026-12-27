module Ships
  # Asks which of a project's time another program already counted and stores the cutoffs (Ships::ShippedElsewhere.refresh), so the next page, the ship form and
  # the ship itself all start from the trimmed hours. Behind the flag `trim_shipped_elsewhere`. Safe to run twice.
  class TrimShippedElsewhereJob < ApplicationJob
    queue_as :default

    def perform(project_id)
      project = Project.find_by(id: project_id)
      Ships::ShippedElsewhere.refresh(project) if project
    end
  end
end
