# frozen_string_literal: true

# bento_dream_revisions got its tenant_isolation policy but never the FORCE
# flag, so the RLS fence reports it unguarded: without FORCE, the unprivileged
# `app` role (which owns the rows it inserts) reads every tenant's revisions.
# ENABLE + FORCE together match every other tenant table in the repo.
class ForceRlsOnBentoDreamRevisions < ActiveRecord::Migration[8.1]
  def change
    execute "ALTER TABLE bento_dream_revisions ENABLE ROW LEVEL SECURITY"
    execute "ALTER TABLE bento_dream_revisions FORCE ROW LEVEL SECURITY"
  end
end
