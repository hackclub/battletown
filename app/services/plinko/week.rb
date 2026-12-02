module Plinko
  # Plinko weeks are the event's weeks (Friday to Thursday, Game::Weeks), also for dates before the event, so a tester's score keeps its Friday bucket.
  module Week
    module_function

    def range(date) = Game::Weeks.range_for(date)
  end
end
