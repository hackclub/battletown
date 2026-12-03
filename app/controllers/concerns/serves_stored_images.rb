# For the controllers that serve a stored picture (ship screenshots, boss art, shop item pictures, avatars). The bytes may come from R2, and R2 may
# be down: that is a 503 with Retry-After and no body, never a 404 and never another picture, and it is never cached.
#
#   include ServesStoredImages
#   ...
#   bytes = stored_image_bytes(ImageStore::Slots::SHIP, image)   # a String; a vanished row is a 404
#
# Order inside an action: authorization first (so a stranger gets the plain 404 with no R2 request), then the conditional GET from the row's own
# sha256 (a 304 needs no R2 call), then this.
module ServesStoredImages
  extend ActiveSupport::Concern

  RETRY_AFTER_SECONDS = 5

  included do
    rescue_from ImageStore::Unavailable, ImageStore::NotConfigured, with: :stored_image_unavailable
  end

  private

  def stored_image_bytes(slot, record)
    slot.read(record) || raise(ActionController::RoutingError, "Not Found")
  end

  # Everything a successful response could have set is removed first (ETag, Last-Modified, expires_in's Cache-Control), then the response says
  # "try again" and that nothing may keep it. The log line has the kind and the code only: no key, no id.
  def stored_image_unavailable(error)
    %w[ETag Last-Modified Expires Content-Disposition Content-Type].each { |name| response.delete_header(name) }
    # expires_in and stale? keep their settings in a hash that Rails turns back into the header when the response is committed, so setting the
    # header alone would lose to a max-age set earlier in the action.
    response.cache_control.clear
    response.cache_control[:no_store] = true
    response.set_header("Cache-Control", "no-store")
    response.set_header("Retry-After", RETRY_AFTER_SECONDS.to_s)
    response.set_header("X-Content-Type-Options", "nosniff")
    Rails.logger.warn("ImageStore: unavailable code=#{error.code}")
    head :service_unavailable
  end
end
