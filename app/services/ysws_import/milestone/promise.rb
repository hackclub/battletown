module YswsImport
  module Milestone
    # The one question every screen asks before it says a word about the Terra bonus: may this person be shown it, and with what numbers? Yes only when
    # the flag `terra_bonus` is on AND they are on Terra's list; then it is Status.for(user) (coins, hours_needed, hours_done, paid), else nil. A screen that
    # gets nil says nothing about coins, so the promise cannot reach someone who is not listed, or anyone while the bonus is off. The numbers are the
    # config's (game.yml terra:), never typed into a screen. Reads the database only, and sends nothing to anyone.
    module Promise
      module_function

      def for(user)
        return unless Features.enabled?(:terra_bonus)

        Status.for(user)
      end

      # The same, but nil once the coins are paid: what the dashboard line is built from (once paid, the line goes away).
      def unpaid_for(user)
        promise = self.for(user)
        promise unless promise&.paid
      end
    end
  end
end
