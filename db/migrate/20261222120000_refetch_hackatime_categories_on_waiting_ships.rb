# The AI, art and Lapse figures of ships waiting for review were measured one category at a time, which counted the same minutes more than once and could
# put a ship over the AI limit, and counted tied heartbeats and time coded after the ship was sent (Ships::AiCoding). Clearing them makes the review page ask Hackatime again. Decided ships keep what they were decided on.
class RefetchHackatimeCategoriesOnWaitingShips < ActiveRecord::Migration[8.1]
  def up
    execute "UPDATE ships SET ai_coding_seconds = NULL, art_seconds = NULL, lapse_seconds = NULL WHERE status = 'submitted'"
  end

  def down
    # Nothing to restore: the figures are asked for again.
  end
end
