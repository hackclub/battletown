module ImageStore
  # The registry: one Slot per image column that exists. Add a new image column here (the schema guard test fails until you do).
  module Slots
    SHIP   = Slot.new(table: "ship_images",    model_name: "ShipImage",       kind: :ship,   content: "content",       key: "storage_key",         content_type: "storage_content_type",         byte_size: "byte_size",       sha256: "sha256",         owner: "user_id")
    BOSS   = Slot.new(table: "boss_images",    model_name: "BossImage",       kind: :boss,   content: "content",       key: "storage_key",         content_type: "storage_content_type",         byte_size: "byte_size",       sha256: "sha256",         owner: nil)
    SHOP   = Slot.new(table: "shop_items",     model_name: "ShopItem",        kind: :shop,   content: "image_content", key: "image_storage_key",   content_type: "image_storage_content_type",   byte_size: "image_byte_size", sha256: "image_sha256",   owner: nil)
    # A shop option's own picture ("White" shows the white mouse): the same columns and kind as an item's, so the key format is the same everywhere.
    OPTION = Slot.new(table: "shop_options",   model_name: "ShopOption",      kind: :shop,   content: "image_content", key: "image_storage_key",   content_type: "image_storage_content_type",   byte_size: "image_byte_size", sha256: "image_sha256",   owner: nil)
    AVATAR = Slot.new(table: "slack_profiles", model_name: "SlackProfile",    kind: :avatar, content: "picture",       key: "picture_storage_key", content_type: "picture_storage_content_type", byte_size: "picture_bytes",   sha256: "picture_sha256", owner: "user_id")
    # The dead bosses.art_* family, still in the table until the contract release. Only the backfill, verify, sweep and counts touch it.
    LEGACY = Slot.new(table: "bosses",         model_name: "R2LegacyBossArt", kind: :boss,   content: "art_content",   key: "art_storage_key",     content_type: nil,                            byte_size: "art_byte_size",   sha256: "art_sha256",     owner: nil)

    ALL = [ SHIP, BOSS, SHOP, OPTION, AVATAR, LEGACY ].freeze

    module_function

    def all = ALL

    # The slots a person's rows can be in (their `owner` column cascades from users).
    def owned = ALL.select(&:owner)

    # The slot for a model class or an instance's class, e.g. Slots.for_model(ShipImage).
    def for_model(model)
      model = model.class unless model.is_a?(Class)
      ALL.find { |slot| slot.model_name == model.name } or raise ArgumentError, "#{model.name} has no image slot"
    end

    def for_table(table) = ALL.find { |slot| slot.table == table.to_s }

    # The keys among `keys` that some row still points at (any slot).
    def referenced(keys)
      keys = Array(keys).compact
      return [] if keys.empty?

      ALL.flat_map { |slot| slot.model.where(slot.key => keys).pluck(slot.key) }.uniq
    end

    def referenced?(key) = referenced([ key ]).any?
  end
end
