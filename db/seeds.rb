# This file should ensure the existence of records required to run the application in every environment (production,
# development, test). The code here should be idempotent so that it can be executed at any point in every environment.
# The data can then be loaded with the bin/rails db:seed command (or created alongside the database with db:setup).
#
# Example:
#
#   ["Action", "Comedy", "Drama", "Horror"].each do |genre_name|
#     MovieGenre.find_or_create_by!(name: genre_name)
#   end

# The launch bosses (idempotent; see Bosses::Seed).
Bosses::Seed.call

# The default shop catalogue from config/prizes.yml (idempotent: adds missing items, never overwrites an edited one).
ShopItems::Seed.call
ShopItems::Seed.attach_placeholder_pictures if Rails.env.development? # local copies show prize pictures too
