namespace :staff_simulation do
  # By hand, for one account: takes every simulated minute back out (StaffSimulation.remove_all!, a "system" audit row), whether or not the
  # person is still staff. For someone dropped from ADMIN_HCA_UIDS before they pressed "Remove all simulated time" (they can no longer reach
  # the panel). Prints numbers only. Ship submits and sticker or merch claims do the same by themselves for anyone who is no longer staff.
  desc "Take all simulated staff time off one account (system removal, audited): staff_simulation:reset[USER_ID]"
  task :reset, [ :user_id ] => :environment do |_, args|
    id = args[:user_id].to_s
    abort "usage: bin/rails \"staff_simulation:reset[USER_ID]\"" unless id.match?(/\A\d{1,12}\z/)

    user = User.find_by(id: id.to_i) or abort("staff_simulation:reset no user with that id")
    done = StaffSimulation.remove_all!(user, trigger: "rake")
    puts "staff_simulation:reset user_id=#{user.id} seconds=#{done[:seconds]} days=#{done[:days]} link_removed=#{done[:link_removed]}"
  end
end
