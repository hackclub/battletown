module YswsImport
  module Milestone
    # What a screen needs to talk about the milestone, for the later screens task: nil when the person is not on Terra's list (so nothing may promise them coins),
    # else { coins:, hours_needed:, hours_done:, paid: }. `hours_done` is their approved hours here, capped at `hours_needed`, to one decimal place. Reads the database
    # only, and ignores the flag (the screens decide whether to show it).
    module Status
      Value = Data.define(:coins, :hours_needed, :hours_done, :paid)

      module_function

      def for(user)
        return unless user && Milestone.listed?(user)

        needed = Milestone.config.hours
        done = [ Milestone.approved_seconds(user) / 3600.0, needed ].min.round(1)
        Value.new(coins: Milestone.config.coins, hours_needed: needed, hours_done: done, paid: Milestone.paid?(user))
      end
    end
  end
end
