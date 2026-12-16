# Frozen string literal: true

# Parent records can use a UUID primary key, but the stock Active Storage migration
# created active_storage_attachments.record_id as bigint. Every attach then cast
# the parent's UUID to an integer (record_id = 0 for ids not starting with a
# digit, or the leading digits otherwise), silently orphaning the attachment:
# attached? queried with the real UUID and never matched.
class UuidRecordIdOnActiveStorageAttachments < ActiveRecord::Migration[8.1]
  def up
    drop_table :active_storage_attachments

    create_table :active_storage_attachments do |t|
      t.string   :name,       null: false
      t.references :record,   null: false, polymorphic: true, index: false, type: :uuid
      t.references :blob,     null: false
      t.datetime :created_at, precision: 6, null: false

      t.index [ :record_type, :record_id, :name, :blob_id ],
              name: :index_active_storage_attachments_uniqueness, unique: true
      t.foreign_key :active_storage_blobs, column: :blob_id
    end
  end

  def down
    drop_table :active_storage_attachments

    create_table :active_storage_attachments do |t|
      t.string   :name,       null: false
      t.references :record,   null: false, polymorphic: true, index: false
      t.references :blob,     null: false
      t.datetime :created_at, precision: 6, null: false

      t.index [ :record_type, :record_id, :name, :blob_id ],
              name: :index_active_storage_attachments_uniqueness, unique: true
      t.foreign_key :active_storage_blobs, column: :blob_id
    end
  end
end
