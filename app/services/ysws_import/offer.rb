module YswsImport
  # The dashboard card for a player who finished onboarding before the import existed and shipped in another YSWS: "Import your projects for N
  # coins", with Import and dismiss. Their ships were stored at sign-in (Matcher), so showing the card asks Airtable nothing. Import makes every
  # ship an inactive project (they keep the project that is active now) and pays the once-only bonus (Bonus: the same key as the onboarding
  # path, so it can never pay twice); dismissing hides the card for good.
  module Offer
    module_function

    # The program to offer, or nil.
    def for(user)
      return unless user&.onboarded?

      keys = user.imported_ships.where(project_id: nil, declined_at: nil).distinct.pluck(:ysws) # one query for every program (the dashboard's query bound)
      Program.all.find { |program| keys.include?(program.key) && !Bonus.credited?(user, program) }
    end

    # Whether this program's card is on offer to them (it can be, for one program, while another's is shown first).
    def offered?(user, program) = user&.onboarded? && ships(user, program).exists? && !Bonus.credited?(user, program)

    # The ships still on offer: stored, not yet projects, not dismissed.
    def ships(user, program) = user.imported_ships.for_program(program.key).where(project_id: nil, declined_at: nil)

    # Imports them, newest first up to the project limit. Returns how many became projects.
    def import!(user, program)
      user.with_lock do
        made = ships(user, program).newest_first.map(&:ensure_project!).compact
        made.first&.make_active! unless user.projects.where(active: true).exists? # theirs stays; with none at all the newest becomes active
        ImportedShip.decline_all!(user, program.key) # the rest (over the limit) are not offered again
        Bonus.credit!(user, program, any: true)
        made.size
      end
    end

    def dismiss!(user, program) = ImportedShip.decline_all!(user, program.key)
  end
end
