require Rails.root.join("lib/tenancy/tenant_rls")

class CreateBentoMessages < ActiveRecord::Migration[8.1]
  def change
    create_table :bento_messages, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.references :business, null: false, type: :uuid, foreign_key: true
      t.references :user, null: true, type: :uuid, foreign_key: true
      t.string :role, null: false
      t.text :content, null: false
      t.text :reasoning_content
      t.string :model
      t.timestamps
    end

    add_index :bento_messages, %i[business_id created_at]

    Tenancy::TenantRls.install!(self, :bento_messages)
  end
end
