# frozen_string_literal: true

# Asynchronous-generation bookkeeping for chat rows:
#   - generation_status / generation_error live on the USER row and track the
#     Sidekiq job answering it (queued -> running -> succeeded | failed).
#   - original_message_id links an assistant reply to the prompt that spawned
#     it; the partial unique index makes reply persistence idempotent under
#     job retries (at most one assistant row per prompt, ever).
class AddGenerationStateToBentoMessages < ActiveRecord::Migration[8.1]
  def up
    add_column :bento_messages, :generation_status, :string
    add_column :bento_messages, :generation_error, :text
    add_column :bento_messages, :original_message_id, :uuid

    add_index :bento_messages,
              :original_message_id,
              unique: true,
              name: :index_bento_messages_on_original_message_id,
              where: "original_message_id IS NOT NULL"
  end

  def down
    remove_index :bento_messages, name: :index_bento_messages_on_original_message_id
    remove_column :bento_messages, :original_message_id
    remove_column :bento_messages, :generation_error
    remove_column :bento_messages, :generation_status
  end
end
