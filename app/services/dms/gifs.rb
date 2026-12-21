module Dms
  # GIFs for engine DMs, ported from Save Point. A variant's `gifs` column is its pool ([{ "url", "alt" }]); config/dm_gifs.yml is the library of pools by
  # Save Point key (celebration, nudge.progress, ...) that a message's seed copies from. Off unless DM_GIFS=1 (read each time, so it can be flipped without
  # a deploy of code), so with the flag off a DM goes out exactly as it did before.
  module Gifs
    LIBRARY = YAML.load_file(Rails.root.join("config/dm_gifs.yml"), aliases: true).freeze

    module_function

    def enabled? = ENV["DM_GIFS"] == "1"

    # The pool for a Save Point key ([] when there is none).
    def pool(key) = LIBRARY[key.to_s].presence || []

    # A random { "url", "alt" } from the pool, or nil for an empty one.
    def pick(pool) = Array(pool).sample

    # The image block for the GIF a send carries: picks one the first time (and stores its url on the send), reuses the stored one afterwards. nil when GIFs
    # are off or the variant has no pool.
    def block_for(send)
      return nil unless enabled?

      pool = Array(send.dm_variant&.gifs)
      return nil if pool.empty?

      gif = pool.find { |entry| entry["url"] == send.gif_url } || pick(pool)
      send.update_column(:gif_url, gif["url"]) if send.persisted? && send.gif_url != gif["url"]
      { type: "image", image_url: gif["url"], alt_text: gif["alt"] }
    end
  end
end
