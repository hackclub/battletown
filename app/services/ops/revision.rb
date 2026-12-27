module Ops
  # Which build of the code this process is running, as a short string. From the first of: the GIT_SHA, SOURCE_VERSION or REVISION environment variable, or the
  # REVISION file the Dockerfile writes into the image (the build's git sha when it was given one, else a hash of the source files, so two images with the same
  # code say the same thing and a changed file says something new). nil when none is there (development, tests). Never raises.
  module Revision
    ENV_KEYS = %w[GIT_SHA SOURCE_VERSION REVISION].freeze
    WEB_KEY = "web_revision".freeze

    module_function

    def current = @current ||= read

    def read
      ENV_KEYS.each do |key|
        value = ENV[key].to_s.strip
        return value.first(12) if value.present?
      end
      file = Rails.root.join("REVISION")
      file.file? ? file.read.to_s.strip.first(12).presence : nil
    rescue StandardError
      nil
    end

    # Reset what current remembered (tests).
    def reset! = @current = nil

    # The web process says which revision it booted on. Best effort: never raises, never blocks boot (the initializer runs it in a thread).
    def record_boot(now: Time.current)
      revision = current
      return unless revision

      OpsState.write(WEB_KEY, revision, now: now)
    rescue StandardError => error
      Rails.logger.warn("Ops::Revision: could not record the boot revision: #{error.class.name}")
      nil
    end

    # [revision, since when the web has been on it], or nil when it has not said.
    def web
      row = OpsState.read(WEB_KEY)
      row && row.value.present? ? [ row.value, row.changed_at ] : nil
    end
  end
end
