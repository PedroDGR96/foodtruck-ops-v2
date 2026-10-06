FactoryBot.define do
  factory :bento_file do
    association :business
    association :user, factory: :user
    sequence(:name) { |index| "arquivo-#{index}.txt" }
    content_type { "text/plain" }
    byte_size { 42 }

    to_create do |file|
      Tenancy.with_business(file.business) { file.save! }
    end
  end
end
