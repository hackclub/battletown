namespace :hca do
  desc "Delete stored Hack Club Auth credentials that have expired (they are also deleted when used). Prints counts only"
  task purge_credentials: :environment do
    JobRun.record("hca:purge_credentials") do |run|
      run[:deleted] = HcaCredential.purge_expired
      puts "hca:purge_credentials deleted=#{run[:deleted]}"
    end
  end
end
