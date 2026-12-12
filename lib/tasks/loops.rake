namespace :loops do
  desc "Send the players who are due to the Loops users table in Airtable (one row per player, matched on Email; email-tools turns the columns into Loops properties). Run every 5 minutes from cron; does nothing while the loops_sync flag is off, and counts a halt when the table's field ids in config/airtable.yml are blank or AIRTABLE_TOKEN is missing."
  task sync: :environment do
    JobRun.record("loops:sync") do |run|
      result = Loops::UserSync.run
      run.merge!(result)
      puts "loops:sync #{result.map { |name, count| "#{name}=#{count}" }.join(' ')}"
      # A halt (no token, a refused token, a changed table, an unset config) is a failed run: the staleness monitor then goes red instead of staying green.
      exit 1 if result[:halted].positive?
    end
  end
end
