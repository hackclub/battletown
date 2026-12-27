# Serves a boss's own picture (the re-encoded WebP kept in the boss library, see BossImage). Public on purpose: the landing page and the
# dashboard show the boss to anyone who can see them, and a boss is not about a person. The picture is the same for everyone, so it is
# cached by the browser for a day (private: no shared cache keeps it), revalidated by ETag (the SHA-256 of the bytes), never sniffed into
# another type and never allowed to run anything. The URLs the pages use carry `?v=<hash prefix>`, so a boss that got another picture is
# fetched fresh at once.
#
# The URL is keyed by BOSS id, not picture id, on purpose: a boss row exists only once it is live, so a picture nobody has seen yet (the
# library is staff-only, Admin::BossImagesController#show) can never be fetched here. The lookup reads the boss and the picture's hash
# WITHOUT the bytes; the bytes are read once, and only when the browser's cache is cold (from the private R2 bucket when the picture has an object
# key, else from Postgres; a 304 needs neither). If R2 cannot answer it is a bare 503 with Retry-After, never a 404 and never another picture. A boss with no picture of its own (it uses the
# built-in one, which the page serves as an asset), an unknown id and a badly formed id all get the plain 404 an unknown path gets.
class BossArtsController < ApplicationController
  include ServesStoredImages

  def show
    boss = Boss.includes(:boss_image).find_by(id: params[:id])
    image = boss&.boss_image
    raise ActionController::RoutingError, "Not Found" unless image

    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Content-Security-Policy"] = "sandbox"
    expires_in 1.day, public: false
    return unless stale?(etag: image.sha256, public: false)

    send_data stored_image_bytes(ImageStore::Slots::BOSS, image), type: BossImage::CONTENT_TYPE, disposition: "inline"
  end
end
