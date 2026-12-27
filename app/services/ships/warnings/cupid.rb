require "net/http"
require "json"

module Ships
  module Warnings
    # Cupid (cupid.hackclub.com) pays for the same Hackatime hours, and the Unified YSWS DB only shows a Cupid claim after Cupid approves and syncs it. Cupid's
    # public game page tells earlier: `listed` is true once the game was submitted to Cupid, `ships` / `approvedHours` count what it approved.
    # See the cupid-double-claim-check memory. Reads one public JSON page; never raises.
    module Cupid
      GAME = %r{\Ahttps://cupid\.hackclub\.com/play/(?<id>[a-z0-9]+)}i

      module_function

      # The game's id from a play link (the playable link, or the repository link when that is one), nil for anything else.
      def game_id(*links) = links.filter_map { |link| GAME.match(link.to_s.strip)&.[](:id) }.first

      # A Hash with "listed", "ships", "approvedHours" or nil (no Cupid link, or Cupid would not answer).
      def lookup(*links, fetch: method(:fetch))
        id = game_id(*links)
        id && fetch.call(id)
      end

      def fetch(id)
        uri = URI("https://cupid.hackclub.com/api/games/#{ERB::Util.url_encode(id)}")
        response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 3, read_timeout: 5) { |http| http.request(Net::HTTP::Get.new(uri)) }
        return unless response.code == "200"

        data = JSON.parse(response.body)
        data.is_a?(Hash) ? data : nil
      rescue StandardError
        nil
      end
    end
  end
end
