module Bosses
  # Tunables from config/game.yml under `boss_art:`. Read through `Bosses::ArtConfig.current`. It answers the same questions as
  # ShipImages::Config (max_upload_bytes, max_pixels, max_edge_px, webp_quality), so ShipImages::Processor can use it, and says how many
  # pictures one upload may hold and how many the library may hold.
  ArtConfig = Data.define(:max_upload_bytes, :max_megapixels, :max_edge_px, :webp_quality, :max_files_per_upload, :max_library_images) do
    def self.current
      @current ||= from_hash(Rails.application.config_for(:game).fetch(:boss_art))
    end

    def self.reset!
      @current = nil
    end

    def self.from_hash(raw)
      config = new(max_upload_bytes: integer(raw, :max_upload_bytes), max_megapixels: integer(raw, :max_megapixels),
                   max_edge_px: integer(raw, :max_edge_px), webp_quality: integer(raw, :webp_quality),
                   max_files_per_upload: integer(raw, :max_files_per_upload), max_library_images: integer(raw, :max_library_images))
      raise ArgumentError, "game.yml: boss_art.max_upload_bytes must be between 1 and #{ShipImage::MAX_BYTES_CEILING}" unless (1..ShipImage::MAX_BYTES_CEILING).cover?(config.max_upload_bytes)
      raise ArgumentError, "game.yml: boss_art.webp_quality must be between 1 and 100" unless (1..100).cover?(config.webp_quality)

      config
    end

    def self.integer(raw, key)
      value = Integer(raw.fetch(key).to_s, 10, exception: false)
      raise ArgumentError, "game.yml: boss_art.#{key} must be a positive whole number" unless value&.positive?

      value
    end

    def max_pixels = max_megapixels * 1_000_000

    # What the Processor calls the thing in its "too big" message.
    def picture_noun = "picture"

    # The largest admin request body: a full upload of pictures plus the form's text and the multipart framing (names and settings forms are
    # tiny and urlencoded, so they never come near it).
    def max_request_bytes = (max_files_per_upload * max_upload_bytes) + 1.megabyte
  end
end
