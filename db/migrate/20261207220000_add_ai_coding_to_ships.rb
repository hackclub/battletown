class AddAiCodingToShips < ActiveRecord::Migration[8.1]
  def change
    # Hackatime's "ai coding" seconds on the ship's window, read once while the ship waits (nil = unknown, so nothing is cut).
    add_column :ships, :ai_coding_seconds, :bigint
    # The AI coding time the reviewer set above Hackatime's figure, with what looked AI-generated (Savepoint's reviewer_ai_coding_hours / reviewer_ai_reason).
    add_column :ships, :reviewer_ai_hours, :decimal, precision: 6, scale: 2
    add_column :ships, :reviewer_ai_reason, :string, limit: 300
    # The stored reason now carries the limits' own words ahead of the reviewer's.
    change_column :ships, :approved_hours_reason, :string, limit: 800
  end
end
