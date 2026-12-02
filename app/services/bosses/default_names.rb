module Bosses
  # The silly names the chain starts with, from config/boss_names.yml. Staff own the list at /admin/bosses/names once Bosses::Seed has added
  # these (once), so a name they delete never comes back.
  module DefaultNames
    PATH = Rails.root.join("config/boss_names.yml").freeze

    module_function

    # Squished, blank-free and without case-insensitive duplicates, each within the name length a boss may have.
    def all
      names = Array(YAML.safe_load_file(PATH).fetch("names")).map { |name| name.to_s.squish }.reject(&:blank?).uniq(&:downcase)
      too_long = names.reject { |name| Boss::NAME_LENGTH.cover?(name.length) }
      raise ArgumentError, "config/boss_names.yml: #{too_long.size} names are longer than #{Boss::NAME_LENGTH.max} characters" if too_long.any?

      names
    end
  end
end
