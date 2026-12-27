# After a dev sign-in (which writes "Mira K" and a verified status over the person), put the fake person back as the seed made them.
# usage: PERSONA=dev-none bin/rails runner script/docs_media/ship_persona.rb
abort "development only" unless Rails.env.development?
abort "refusing to run against battletown_development" if ActiveRecord::Base.connection_db_config.database == "battletown_development"
PEOPLE = {
  "dev-none" => [ "Mira Chen", "Mira", "Chen", "verified" ],
  "dev-empty" => [ "Theo Park", "Theo", "Park", "needs_submission" ],
  "dev-terra-none" => [ "Noah Alvarez", "Noah", "Alvarez", "verified" ]
}.freeze
name, first, last, status = PEOPLE.fetch(ENV.fetch("PERSONA"))
User.find_by!(hca_uid: ENV.fetch("PERSONA")).update_columns(display_name: name, first_name: first, last_name: last, verification_status: status, ysws_eligible: status == "verified")
puts "ok"
