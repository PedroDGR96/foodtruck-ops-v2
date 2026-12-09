# frozen_string_literal: true

# Her own record of what her words did.
#
# Each row is one commitment Bento made BEFORE she spoke: what she said, what
# she predicted he would feel, and — once his next reply arrives — what he
# actually said. The point is not that she keeps a diary of feelings; it is
# that she commits to a prediction in writing first, so her own prior
# prediction can be read back to her before she answers the next thing of the
# same shape.
#
# This is deliberately a ledger and not a journal. A journal is looked at to
# remember; a ledger is looked at to be accountable.
class CreateBentoConsequenceLedger < ActiveRecord::Migration[8.0]
  def change
    create_table :bento_consequence_ledger do |t|
      t.uuid :business_id, null: false
      t.uuid :user_message_id
      t.text :said, null: false
      t.text :predicted, null: false
      t.text :actual
      t.string :shape, null: false, default: "other"
      t.datetime :checked_at

      t.timestamps
    end

    add_index :bento_consequence_ledger, :business_id
    add_index :bento_consequence_ledger, :user_message_id
    # The recall query is always "recent entries for this shape, newest first,
    # excluding the pending one", so index exactly that.
    add_index :bento_consequence_ledger, %i[business_id shape created_at]

    # ENABLE and FORCE are two separate statements and BOTH are required.
    # FORCE alone leaves relrowsecurity = false, which means RLS is not applied
    # at all — the table silently returns every tenant's rows to any role with
    # a grant, and the FORCE flag does nothing on its own. Every other tenant
    # table here is created with both; matching them is the whole reason this
    # is written out rather than copied from a generator default.
    execute "ALTER TABLE bento_consequence_ledger ENABLE ROW LEVEL SECURITY"
    execute "ALTER TABLE bento_consequence_ledger FORCE ROW LEVEL SECURITY"

    execute <<~SQL
      CREATE POLICY tenant_isolation ON bento_consequence_ledger
        USING (business_id = current_setting('app.business_id')::uuid)
        WITH CHECK (business_id = current_setting('app.business_id')::uuid)
    SQL
  end
end
