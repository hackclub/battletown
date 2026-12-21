# A player's (or a rejection's) discarded draft becomes a withdrawn ship, and an unfinished draft may have no description or repository link yet
# (Ships::Withdraw). The two database checks that demanded both on every non-draft ship refused that row, so throwing the draft away failed (and,
# with it, rejecting a project that had one). A discarded draft was never shipped, so a withdrawn ship no longer needs either. Every other
# status (submitted, approved, rejected, changes needed) still does, and a ship that was submitted had both when it went in.
class LetWithdrawnShipsLackDescriptionAndRepo < ActiveRecord::Migration[8.1]
  def up
    swap "status IN ('draft', 'withdrawn')"
  end

  def down
    swap "status = 'draft'"
  end

  private

  def swap(exempt)
    remove_check_constraint :ships, name: "ships_description_required_check"
    add_check_constraint :ships, "#{exempt} OR (description IS NOT NULL AND char_length(btrim(description)) >= 1)", name: "ships_description_required_check"
    remove_check_constraint :ships, name: "ships_repo_required_check"
    add_check_constraint :ships, "#{exempt} OR repo_url IS NOT NULL", name: "ships_repo_required_check"
  end
end
