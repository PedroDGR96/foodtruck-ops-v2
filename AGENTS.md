# AGENTS.md — bentolocal-ops (derived from foodtruck-ops)

Run everything through the compose stack mounted at the repo root. The app image
is built on first `run`; subsequent runs hit the cache and are fast.

Local services (see `compose.yml`):
- web: `http://localhost:4002` (dev app services run on the host network; Rails binds `127.0.0.1:4002` directly — the box's firewall drops container→host traffic)
- postgres: `127.0.0.1:5435` (container `5432`, TLS with `sslmode=require`)
- redis: `127.0.0.1:6382` (container `6379`)
- Host daemons reached over loopback from the app: LM Studio `127.0.0.1:8000`, whisper `127.0.0.1:8091`

## Run the test suite
**After any new migration**, also run `bin/db-prepare` against the compose `test` DB
(`bentolocal_ops_test`) or targeted rspec shows stale-schema failures — `bin/ci` prepares
its own `bentolocal_ops_test_t13` internally.
```bash
docker compose --profile test run --rm \
  -e DATABASE_URL=postgresql://app:app@db:5432/bentolocal_ops_test?sslmode=require \
  -e RAILS_ENV=test \
  test bundle exec rspec
```
- The DB lives in the `db` service (`postgres:17`); it's healthy within `~3s` after `up`.
- The app role needs `CONNECT` on the test DB (granted by `bin/ci`); if a fresh DB is used, run
  `docker compose run --rm --no-deps -e DATABASE_URL=postgresql://app_owner:app_owner@db:5432/bentolocal_ops_test?sslmode=require test bin/db-prepare`
  then `psql "$DATABASE_URL" -c "GRANT CONNECT ON DATABASE bentolocal_ops_test TO app;"`.
- **Backups must run as a BYPASSRLS role.** Every tenant table has `FORCE ROW LEVEL SECURITY`
  (`lib/tenancy/tenant_rls.rb:22`), so the policy also binds the table owner. `app_owner` works for
  `pg_dump` only because it is a superuser (`rolsuper = t`, `rolbypassrls = t`) — that is also why the
  `db-prepare` credential above dumps correctly. **Dumping as `app` does not silently produce an empty
  backup:** `pg_dump` exits `1` with `query would be affected by row-level security policy for table
  "audit_logs"`. The residue is a **partial file that is missing every tenant table** and is already
  written before the abort — its size just tracks the scope you asked for (tens of bytes with
  `--table=<one tenant table>`, ~118 KB for a full schema dump).
  - Any backup wrapper **must check the exit code and must count rows**, never file size or existence.
  - If `rolsuper` is ever dropped from `app_owner` (a reasonable hardening step), the only documented
    credential in this file stops producing complete dumps, and the failure becomes a loud `exit 1`
    that a `|| true` or `set +e` wrapper would turn back into the silent empty backup.

## Run the full CI gate (lint + security + tests + coverage)
```bash
bin/ci
```
Equivalent to, in order: `rubocop`, `brakeman --no-pager`, `rspec`.
The pass bar is **rspec 0 failures** AND **SimpleCov `minimum 95` / `minimum_per_file 95`** (overall + per-file).
`bin/ci` uses `bentolocal_ops_test_t13`; the compose `test` service defaults to `bentolocal_ops_test`.

## Local checks only
```bash
# type/check style (fast, no DB)
docker compose --profile test run --rm -e RAILS_ENV=test test bundle exec rubocop
docker compose --profile test run --rm -e RAILS_ENV=test test bundle exec brakeman --no-pager
```

## ⚠️ Critical project constraint — tenancy & RLS
Tenant isolation is **Postgres RLS**, not AR scopes alone. Every tenant table has:
```sql
CREATE POLICY tenant_isolation ON <t>
  USING (business_id = current_setting('app.business_id')::uuid)
  WITH CHECK (business_id = current_setting('app.business_id')::uuid);
```
- The GUC `app.business_id` is set only inside `Tenancy.with_business(business).{ do ... }`
  (`lib/tenancy.rb`). It does `SET LOCAL app.business_id = <id>` and `RESET`s on exit.
- `BusinessScoped` (`app/models/concerns/business_scoped.rb`) adds a default scope
  `where(business_id: Current.business_id!)` — `Current.business_id!` **raises** if unset.
- **Never run AR queries or raw SQL on tenant tables outside `with_business`.** If you do, the
  RLS policy evaluates `current_setting('app.business_id')::uuid` against an empty/unset GUC and
  PostgreSQL raises `PG::InvalidTextRepresentation: ERROR: invalid input syntax for type uuid: ""`.
- Production entry points are covered: a per-request tenant block (see
  `config/initializers/auth_audit.rb`) + Sidekiq `Tenancy` middleware
  (`lib/tenancy/sidekiq_server_middleware.rb`). Background/console callers must wrap in
  `Tenancy.with_business(...)`.
- If a service returns a hash holding a lazy `ActiveRecord::Relation`, materialize it (`.to_a`)
  inside the tenant block — a relation read outside `with_business` triggers the same `uuid: ""` error.

## Test data
- Use FactoryBot factories in `spec/factories/*`. Many factories define a custom `to_create` that
  nests `Tenancy.with_business(record.business) { record.save! }` — do not duplicate that nesting
  in specs; just `create(:thing, business: business)` inside your own `with_business`.
- `use_transactional_fixtures = true` (rails_helper) — each example rolls back; no manual cleanup.

## Style
- Ruby 3.4, Rails 8.1, RuboCop (default+rails cops). One-line `it { expect { ... }.to ... }` is fine.
- Do not silence the SimpleCov per-file gate by editing `spec/spec_helper.rb`; cover the file.