FactoryBot.define do
  factory :bento_message do
    association :business
    role { "user" }
    content { "Olá, Bento!" }

    to_create do |message|
      Tenancy.with_business(message.business) { message.save! }
    end
  end
end
