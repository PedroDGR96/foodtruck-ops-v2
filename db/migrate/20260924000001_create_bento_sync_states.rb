# Infra K/V table driving the road<->Postgres sync bridge, deliberately OUTSIDE
# the tenancy/RLS system (like active_storage): a watermark must be readable and
# writable without a tenant context. Keys are namespaced per business by value,
# not by row, e.g. "export_id:<business_id>" or "import_sig:<business_id>:<file>".
class CreateBentoSyncStates < ActiveRecord::Migration[8.1]
  def change
    create_table :bento_sync_states do |t|
      t.string :key, null: false
      t.string :value, null: false
      t.timestamps
    end

    add_index :bento_sync_states, :key, unique: true
  end
end
