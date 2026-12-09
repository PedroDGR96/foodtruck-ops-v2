require Rails.root.join("lib/tenancy/tenant_rls")

class CreateBentoLongTermMemories < ActiveRecord::Migration[8.1]
  def change
    create_table :bento_long_term_memories, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.references :business, null: false, type: :uuid, foreign_key: true
      t.date :period, null: false
      t.text :summary, null: false
      t.text :body, null: false
      t.datetime :pruned_through, null: false
      t.timestamps
    end

    add_index :bento_long_term_memories, %i[business_id period], unique: true

    Tenancy::TenantRls.install!(self, :bento_long_term_memories)
  end
end
