module YswsImport
  # The stand-in source: no token, no network. In development an email at example.com or crescent.test finds three Crescent ships ("one@..."
  # finds one, "none@..." finds none), and "terra...@example.com" or terra.test finds Terra's, so the whole flow can be clicked locally. Tests set
  # `Fake.directory = { ["crescent", "email"] => [Ship, ...] }` (program key and email); with none set, nothing is ever found outside development. `Fake.error = true` makes every call fail like an Airtable that is down.
  class Fake
    class << self
      attr_accessor :directory, :error

      def reset!
        self.directory = nil
        self.error = nil
      end

      # A solid-color picture, so the screenshot slot has something real to show.
      def picture(red, green, blue)
        Vips::Image.black(640, 480).new_from_image([ red, green, blue ]).cast(:uchar).pngsave_buffer
      end
    end

    # Real-looking screenshots (a game, a notes app, a clock) for the sample ships, so the dev screens show pictures the way real ships do.
    DEV_SCREENSHOTS = Pathname.new(__dir__).join("dev_screenshots")

    SAMPLES = [
      [ "Pixel Garden", "https://github.com/mira-k/pixel-garden", "https://pixel-garden.vercel.app", Date.new(2026, 11, 20), 14.5, "pixel-garden",
        "A cozy browser game where you plant pixel flowers, water them every day and trade seeds with friends. Built with plain JavaScript and canvas, with a save system and 40 flowers to unlock." ],
      [ "Tide Notes", "https://github.com/mira-k/tide-notes", "https://tide-notes.netlify.app", Date.new(2026, 11, 2), 9.0, "tide-notes",
        "A tiny notes app that groups your thoughts by the tide: morning, noon and night. Syncs to your own GitHub gist so nothing is stored on a server." ],
      [ "Moon Clock", "https://github.com/mira-k/moon-clock", "https://mira-k.github.io/moon-clock", Date.new(2026, 10, 14), 6.5, "moon-clock",
        "A desk clock for a small screen that shows the time, the moon phase and your next three calendar events. Written in Python for a Raspberry Pi." ]
    ].freeze

    DEV_EMAILS = {
      "crescent" => /\A(mira|one|none|crescent)[^@]*@(example\.com|crescent\.test)\z/,
      "terra" => /\Aterra[^@]*@(example\.com|terra\.test)\z/
    }.freeze

    def ships_for(email, program: Program.find("crescent"))
      raise ::Airtable::Error::ConnectionFailed if self.class.error

      key = email.to_s.strip.downcase
      return self.class.directory.fetch([ program.key, key ], []) if self.class.directory
      return [] unless Rails.env.development? && key.match?(DEV_EMAILS.fetch(program.key))

      count = key.match?(/\A(none|terra-none)/) ? 0 : (key.match?(/\A(one|terra-one)/) ? 1 : 3)
      SAMPLES.first(count).each_with_index.map do |(title, code, demo, day, hours, _color, text), index|
        Ship.new(record_id: "recFake#{Digest::SHA1.hexdigest("#{program.key}:#{key}").first(8)}#{index.to_s.rjust(6, '0')}", title: title, description: text,
                 code_url: code, playable_url: demo, screenshot_url: "fake:#{index}", approved_on: day, hours: hours)
      end
    end

    def status(program: nil)
      raise ::Airtable::Error::ConnectionFailed if self.class.error

      [ SAMPLES.size, SAMPLES.size ]
    end

    def screenshot_bytes(ship, timeout: nil)
      return unless ship.screenshot_url.to_s.start_with?("fake:")

      File.binread(DEV_SCREENSHOTS.join("#{SAMPLES.fetch(ship.screenshot_url.delete_prefix("fake:").to_i)[5]}.png"))
    end
  end
end
