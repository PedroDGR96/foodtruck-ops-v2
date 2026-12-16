# Idempotent bootstrap seed: creates the "FoodTruck Ops" business and its single
# owner account. Safe to run on any environment; re-running upserts in place.
business = Business.find_or_initialize_by(name: "FoodTruck Ops")
business.assign_attributes(
  currency: "BRL",
  timezone: "America/Sao_Paulo",
  active: true
)
business.save!

owner_password = ENV.fetch("OWNER_PASSWORD", "password123")
owner = User.unscoped.find_or_initialize_by(email: "owner@foodtruck.local")
owner.assign_attributes(
  name: "FoodTruck Owner",
  role: "owner",
  business: business,
  active: true,
  password: owner_password,
  password_confirmation: owner_password
)
Tenancy.with_business(business) { owner.save! }

puts "Seeded business: #{business.name} (#{business.currency} / #{business.timezone})"
puts "Owner account: #{owner.email}"
