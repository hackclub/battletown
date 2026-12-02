module Bosses
  # Picks the picture and the name of the next boss from the lists staff keep on the admin dash. Random, but never the same picture or name
  # twice in a row while there is a choice.
  #
  #   Bosses::Pool.pick(previous: the_boss_that_just_fell)   # => [boss_image_id or nil, "Sir Segfault the Unhandled"]
  #
  # - Pictures: the ids of the ENABLED library pictures (ids only: the bytes are never read here). The previous boss's picture is dropped when more
  #   than one remains. None enabled gives nil, which means the built-in placeholder art.
  # - Names: every name in the list; a case-insensitive match of the previous boss's name is dropped when more than one remains. An empty list
  #   gives "Boss", so the chain never fails for lack of a name (the chain number stays in `number`, not in the name).
  #
  # Ids and names are plucked and sampled in Ruby with an injectable Random, so tests are deterministic (no ORDER BY random()).
  module Pool
    module_function

    def pick(previous: nil, number: nil, random: Random)
      number ||= (previous&.number || Boss.maximum(:number) || 0) + 1
      [ pick_image(previous, random), pick_name(previous, number, random) ]
    end

    def pick_image(previous, random)
      ids = BossImage.eligible.order(:id).pluck(:id)
      ids -= [ previous.boss_image_id ] if previous&.boss_image_id && ids.size > 1
      ids.sample(random: random)
    end

    def pick_name(previous, number, random)
      names = BossName.order(:id).pluck(:name)
      names = names.reject { |name| name.casecmp?(previous.name) } if previous && names.size > 1 && names.any? { |name| !name.casecmp?(previous.name) }
      names.sample(random: random) || "Boss"
    end
    private_class_method :pick_image, :pick_name
  end
end
