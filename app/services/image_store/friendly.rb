module ImageStore
  # What a person is told when a picture could not be saved because image storage failed (R2 down, slow, refused, or switched on but not set up).
  # The same sentence for everyone, and staff also get the error CODE (a word like `timeout`, never a message from the SDK, a key or a host), so
  # they can tell "R2 is down" from "R2 is not configured" without opening the logs. Players never see the code.
  module Friendly
    module_function

    NOT_CONFIGURED_FOR_STAFF = "Image storage (R2) is switched on but not configured. Nothing was saved.".freeze

    # `what` is the plural-agnostic noun ("picture", "screenshots"); `actor` is whoever is saving (staff are the ones shown the code).
    def message(error, actor: nil, what: "picture")
      log(error, what)
      staff = actor.respond_to?(:admin?) && actor.admin?
      return NOT_CONFIGURED_FOR_STAFF if staff && error.is_a?(NotConfigured)

      text = "We couldn't save your #{what} just now, so nothing was saved. Please try again in a minute."
      staff ? "#{text} (image storage: #{error.code})" : text
    end

    # Flag on and R2 not set up is the one failure nobody should miss: logged at error with the code only (a failed put logs itself). `message`
    # calls it; a caller that words the message itself (the boss library) calls it directly.
    def log(error, what)
      return unless error.is_a?(NotConfigured)

      Rails.logger.error("ImageStore: upload refused, storage is switched on but not configured code=#{error.code} for=#{what.to_s.first(40)}")
    end
  end
end
