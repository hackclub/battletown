# Serves a quest's picture (the re-encoded WebP kept in the quests row, see Quest). Signed in only, and only while the `quests` flag is on for the
# person; a quest that has not gone live yet is shown to staff only (everyone else gets the plain 404 an unknown path gets). Cached privately and
# revalidated by ETag (the SHA-256 of the bytes), never sniffed into another type and never allowed to run anything.
class QuestImagesController < ApplicationController
  before_action :require_login

  def show
    require_feature!(:quests, current_user)
    quest = Quest.daily.where.not(image_sha256: nil).select(:id, :starts_on, :image_sha256).find(params[:id])
    raise ActionController::RoutingError, "Not Found" unless current_user.admin? || quest.starts_on <= Hours::Days.today(current_user)

    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Content-Security-Policy"] = "sandbox"
    expires_in 1.day, public: false
    return unless stale?(etag: quest.image_sha256, public: false)

    send_data Quest.where(id: quest.id).pick(:image_content), type: Quest::CONTENT_TYPE, disposition: "inline"
  end
end
