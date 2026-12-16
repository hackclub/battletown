module Dms
  # The {variables} each engine message can use in its copy and button links: what they mean, a sample value, and (when the player's own data gives it) how to
  # fill them in for a chosen player. The admin form lists them and the live preview fills them in; the code that offers a message passes the real values.
  # A message key with no entry here gets DEFAULT.
  module Variables
    Definition = Struct.new(:name, :description, :sample, :from_player, keyword_init: true) do
      def derivable? = !from_player.nil?
    end

    DEFINITIONS = [
      Definition.new(name: "name", description: "the player's first name", sample: "Sam", from_player: ->(user) { user.display_name.to_s.split.first.presence }),
      Definition.new(name: "prize", description: "the prize the player picked", sample: "Mechanical keyboard",
                     from_player: ->(user) { user.prize_key.present? ? Prize.find(user.prize_key)&.name : nil }),
      Definition.new(name: "project_name", description: "the player's most recently changed project", sample: "Pixel Forge",
                     from_player: ->(user) { user.projects.order(updated_at: :desc).first&.name }),
      Definition.new(name: "hours_today", description: "hours coded today", sample: "1.5"),
      Definition.new(name: "streak", description: "days in a row the player has coded", sample: "4"),
      Definition.new(name: "uncommitted_hours", description: "hours coded since the last commit", sample: "1.5"),
      Definition.new(name: "hours_unshipped", description: "hours coded since the last ship", sample: "5"),
      Definition.new(name: "dashboard_url", description: "the dashboard (a whole address, for a button link)", sample: nil, from_player: ->(_user) { Notifications::Links.dashboard }),
      Definition.new(name: "projects_url", description: "the Link Hackatime projects pop-up on the dashboard (a whole address, for a button link)", sample: nil, from_player: ->(_user) { Notifications::Links.projects }),
      Definition.new(name: "ship_url", description: "the ship form of the player's project (a whole address, for a button link)", sample: nil,
                     from_player: ->(user) { (project = user.projects.order(updated_at: :desc).first) ? Notifications::Links.ship_form(project.id) : nil })
    ].freeze
    BY_NAME = DEFINITIONS.index_by(&:name).freeze

    DEFAULT = %w[name prize dashboard_url].freeze
    BY_KEY = {
      "intro" => %w[prize],
      "cheer" => %w[name hours_today streak dashboard_url],
      "project_link" => %w[name project_name projects_url],
      "commit_reminder" => %w[name project_name uncommitted_hours dashboard_url],
      "ship_reminder_dm" => %w[name project_name hours_unshipped ship_url]
    }.freeze

    Values = Struct.new(:values, :sample_names, keyword_init: true)

    module_function

    def for_key(key) = BY_KEY.fetch(key.to_s, DEFAULT).filter_map { |name| BY_NAME[name] }

    def names(key) = for_key(key).map(&:name)

    # The values for a preview. With no player every variable has a sample value. With a player, a variable their data can give is filled from it (and is
    # missing when their data has nothing, for example no prize picked yet), and the others fall back to the sample, listed in `sample_names`.
    def values(key, user = nil)
      values = {}
      sample_names = []
      for_key(key).each do |definition|
        if user && definition.derivable?
          value = definition.from_player.call(user)
          values[definition.name] = value unless value.nil?
        else
          values[definition.name] = definition.sample || definition.from_player&.call(User.new(display_name: "Sam Sample"))
          sample_names << definition.name
        end
      end
      Values.new(values: values, sample_names: sample_names)
    end
  end
end
