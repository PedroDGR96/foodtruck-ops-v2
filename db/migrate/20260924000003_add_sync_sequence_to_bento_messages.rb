class AddSyncSequenceToBentoMessages < ActiveRecord::Migration[8.1]
  def up
    add_column :bento_messages, :sync_sequence, :bigint
    execute "CREATE SEQUENCE bento_message_sync_sequence"
    execute <<~SQL
      UPDATE bento_messages
      SET sync_sequence = nextval('bento_message_sync_sequence')
      FROM (
        SELECT id
        FROM bento_messages
        ORDER BY created_at, id
      ) AS ordered
      WHERE bento_messages.id = ordered.id
    SQL
    change_column_default :bento_messages, :sync_sequence, -> { "nextval('bento_message_sync_sequence'::regclass)" }
    change_column_null :bento_messages, :sync_sequence, false
    add_index :bento_messages, %i[created_at sync_sequence]
  end

  def down
    remove_index :bento_messages, %i[created_at sync_sequence]
    remove_column :bento_messages, :sync_sequence
    execute "DROP SEQUENCE IF EXISTS bento_message_sync_sequence"
  end
end
