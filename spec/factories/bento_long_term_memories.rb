FactoryBot.define do
  factory :bento_long_term_memory do
    association :business
    sequence(:period) { |index| Date.new(2025, 1, 1).end_of_month + index.months }
    summary { "Resumo da memória" }
    body { "Conteúdo condensado" }
    pruned_through { Time.current }

    to_create do |memory|
      Tenancy.with_business(memory.business) { memory.save! }
    end
  end
end
