module YswsImport
  # Where an unfinished person stands with the programs they have ships in. nil when there is nothing to offer: they have no matching ships,
  # have finished onboarding, or chose to start something new.
  #
  #   :projects  ships found, no choice made yet        -> the "continue a project or start something new" screen
  #   :pledge    a project picked, onboarding unfinished -> the rules, then the welcome coins
  module Choice
    Standing = Data.define(:program, :step)

    module_function

    def for(user)
      return if user.nil? || user.onboarded?

      Program.all.each do |program|
        ships = user.imported_ships.for_program(program.key)
        next if ships.none?
        return Standing.new(program: program, step: :pledge) if ships.picked.exists?
        return Standing.new(program: program, step: :projects) if ships.where(declined_at: nil).exists?
      end
      nil
    end
  end
end
