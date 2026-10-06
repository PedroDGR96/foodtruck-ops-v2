class AddUniqueBentoLongTermMemoryPeriod < ActiveRecord::Migration[8.1]
  def change
    remove_index :bento_long_term_memories, column: %i[business_id period], name: "index_bento_long_term_memories_on_business_id_and_period"
    add_index :bento_long_term_memories, %i[business_id period], unique: true,
              name: "index_bento_long_term_memories_on_business_id_and_period"
  end
end
