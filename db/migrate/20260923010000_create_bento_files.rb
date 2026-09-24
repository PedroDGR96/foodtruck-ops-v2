require Rails.root.join("lib/tenancy/tenant_rls")

class CreateBentoFiles < ActiveRecord::Migration[8.1]
  def change
    create_table :bento_files, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.references :business, null: false, type: :uuid, foreign_key: true
      t.references :user, null: true, type: :uuid, foreign_key: true
      t.string :name, null: false
      t.text :note
      t.string :content_type
      t.bigint :byte_size
      t.timestamps
    end

    add_index :bento_files, %i[business_id created_at]

    Tenancy::TenantRls.install!(self, :bento_files)
  end
end
