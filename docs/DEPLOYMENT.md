# Deployment — production Docker image

The production deployment is a single container built from the multi-stage
`Dockerfile` (`production` target) and launched through the `production`
service in `compose.yml` (profile `prod`). It serves the Rails app over HTTP on
port 3000.

## Overview

- **Image** — `Dockerfile` target `production`: sets `RAILS_ENV=production`,
  enables static file serving, precompiles assets (`assets:precompile`), drops
  `tmp/cache`, and runs `bin/rails server -b 0.0.0.0`.
- **Runtime** — `production` compose service, profile `prod`, port `3000`.
  Secrets come from the environment; uploaded files are stored on the
  container's local disk (`config.active_storage.service = :local`).
- **Database** — a managed PostgreSQL instance (RDS/Aurora/Cloud SQL) reached
  through `DATABASE_URL`. The `db` container from the dev loop is **not** part
  of this deployment.

> **Background jobs**: the production image runs the web process only. If the
> deployment needs Sidekiq workers, launch a second container from the same
> image with the command `bundle exec sidekiq` and a shared `REDIS_URL`.

## Prerequisites

- Docker Engine with Compose V2
- A Linux VM (e.g. Ubuntu on EC2) with ports 3000 reachable
- A PostgreSQL instance with a **migration-owner** and an **application** role
- The app image secrets (see below)

## Deployment steps

### 1) Build and launch

From the repo root:

```bash
docker compose --profile prod up -d --build production
```

### 2) Environment variables

Supply these to the container (via `docker compose --profile prod up -e ...`,
an `.env` file, or the orchestration layer):

| Variable            | Purpose                                                        |
|---------------------|----------------------------------------------------------------|
| `DATABASE_URL`      | `postgresql://app:...@host:5432/bentolocal_ops_production` — application role, **NOBYPASSRLS** |
| `REDIS_URL`         | Redis connection used by Sidekiq / caching                     |
| `RAILS_MASTER_KEY`  | Master key for `config/credentials/production.yml.enc`         |

`SECRET_KEY_BASE` is derived from encrypted credentials; set it explicitly only
if you do not ship `RAILS_MASTER_KEY`.

### 3) Prepare the database (migration-owner)

Migrations and seeds must run as the **migration-owner** role, and the app role
needs table grants. The dev image includes `bin/db-prepare`, which does both:

```bash
docker compose run --rm --no-deps \
  -e DATABASE_URL='postgresql://migrator:<PASSWORD>@<db-host>:5432/bentolocal_ops_production' \
  web bin/db-prepare
```

This runs `rails db:prepare` and then grants `app` `USAGE` on the schema plus
`SELECT/INSERT/UPDATE/DELETE` on all tables and `USAGE/SELECT/UPDATE` on all
sequences (including default privileges). Run it once before the first boot and
after any schema migration.

### 4) Health checks

The container exposes `/up` (`rails/health#show`), which returns `200` when the
app boots against a healthy database and `500` otherwise.

**Which port you use depends on where the probe runs**, because the production service
publishes `"4002:3000"` — `4002` on the host, `3000` inside the container:

| Probe runs | Correct address | Why |
|---|---|---|
| Inside the container (Docker/Compose healthcheck) | `http://localhost:3000/up` | The image runs `bin/rails server -b 0.0.0.0` (`EXPOSE 3000`); nothing listens on `4002` in there. |
| Outside it, from the host (load-balancer, `curl` by hand) | `http://localhost:4002/up` | That is the published host-side port. |

So for the **container healthcheck**:

```yaml
healthcheck:
  test: ["CMD", "curl", "-sSf", "http://localhost:3000/up"]
  interval: 15s
  timeout: 10s
  retries: 3
```

A load-balancer probe sitting outside the container network uses `4002` instead.

> The `dev` profile is the odd one out: it overrides the command with
> `rails server -b 127.0.0.1 -p 4002`, so the dev container really does answer on
> `4002` and not on `3000`. Verified: inside the dev container `4002` returns `200`
> and `3000` refuses the connection. Do not copy the dev port into a production
> healthcheck, and do not "fix" a dev healthcheck that says `4002` — it is correct
> for the profile it is in.

## Multi-tenant security in production

- The app connects as the non-owner `app` role (**NOBYPASSRLS**, created by
  `docker/postgres/init-app-role.sql` in dev and by the DB admin in prod).
- Tenant-scoped tables carry `FORCE ROW LEVEL SECURITY` and a
  `tenant_isolation` policy keyed on the `app.business_id` GUC (see
  TENANCY.md). Even a compromised app query cannot read another tenant's rows.
- Migrations and seeds always run as `migrator` (no superuser), never as `app`.

## Backups

The app does not manage backups. Use the database provider's point-in-time
recovery / snapshots. Static uploads live on the container's disk — attach
persistent storage or move ActiveStorage to S3 (`config/storage.yml`) before
running multiple instances.

## Scaling

The compose target is a single container on a fixed port — suitable for one VM.
For horizontal scale, run multiple instances behind a load balancer with a
shared database and a shared/object storage for uploads. `Kamal` is vendored in
the Gemfile and is the recommended path for multi-host deploys.

## Graceful shutdown

The Rails server handles `SIGTERM` and drains in-flight requests before
exiting. Stop with `docker compose --profile prod stop production`; `down`
removes the container.

## Host services (outside the container)

Two pieces of Bento's runtime are **not** in the image and are **not** started by
compose. Deploying the app without them leaves Bento able to go silent with no
explanation:

| Unit | Purpose | Without it |
|------|---------|-----------|
| `config/systemd/bento-whisper.service` | speech-to-text daemon on `127.0.0.1:8091` | voice input stops working |
| `config/systemd/bento-message-reap.{service,timer}` | concludes messages stranded in `queued`/`running` | a lost job leaves the console polling forever for a reply that can never arrive |

The reaper is the important one. `BentoPromptJob.mark_exhausted` is the only other
path that writes `failed`, and it fires from Sidekiq's server middleware — so if the
worker dies, or the job is lost from the queue, nothing concludes the row. That is
the 2026-10-01 blackout: seven messages sat at `queued` with no reply, and the
database never lost them. The reaper never re-enqueues (the payload is not
persisted, so it cannot be reconstructed) and never fabricates a reply; it marks
the row honestly so the console can say something true.

### Install

```bash
cp config/systemd/bento-message-reap.{service,timer} ~/.config/systemd/user/
cp config/systemd/bento-whisper.service        ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now bento-message-reap.timer
systemctl --user enable --now bento-whisper.service
```

The reaper service is `After=`/`Requires=bentolocal-ops.service`, so it waits for the
stack that starts the containers, and it runs the sweep inside the **`web`** container
rather than `worker` — if the worker is down, which is one of the failures this exists
to cover, `web` and the database can still be reached. Output goes to the journal, so
there is no log directory to create.

> **Check the installed copy against the repo copy.** These units also exist under
> `~/.config/systemd/user/`, and the installed pair is not automatically the repo pair.
> A hand-installed variant was found passing `bento:messages:reap[7200]`, which reaps on
> two hours while the reason it stores claims 40 minutes — see below. After any change
> here, `diff ~/.config/systemd/user/bento-message-reap.service config/systemd/bento-message-reap.service`
> and re-copy.

These are **user** units, so they only fire without an active login session while
lingering is enabled — check with `loginctl show-user "$USER" -p Linger`. If that
says `Linger=no`, either enable it (`loginctl enable-linger "$USER"`) or install
them as system units in `/etc/systemd/system` instead. A reaper that silently stops
is the exact failure it exists to prevent.

### Verify

```bash
systemctl --user list-timers bento-message-reap.timer   # next elapse, last run
systemctl --user start bento-message-reap.service       # run one sweep now
journalctl --user -u bento-message-reap.service -n 20   # "bento:messages:reap reaped=N"
```

The unit's `WorkingDirectory` and its `ExecStart` binary are both **host** paths, and
the test suite only ever runs inside a container (checkout bind-mounted at `/rails`,
docker not installed) — so no spec can confirm either resolves on the operator's box.
Check them there:

```bash
UNIT=~/.config/systemd/user/bento-message-reap.service
sed -n 's/^WorkingDirectory=//p' "$UNIT" | sed "s|%h|$HOME|" \
  | xargs -I{} test -d {} && echo "WorkingDirectory OK" || echo "WorkingDirectory MISSING"
sed -n 's|^ExecStart=\([^ ]*\).*|\1|p' "$UNIT" \
  | xargs -I{} test -x {} && echo "ExecStart binary OK" || echo "ExecStart binary MISSING"
```

The sweep runs `bento:messages:reap` **without** an age argument, so it reaps on
`BentoStuckMessageReaper::STUCK_AFTER` (40 minutes). That is deliberate: the reason
string written into `generation_error` interpolates the same constant, so passing
`reap[N]` would mark rows failed after N seconds while telling Pedro they died after
40 minutes. 40 minutes is also the validated threshold — it clears the worst observed
generation (550s with tool rounds), the 300s client read timeout, and Sidekiq's
backoff across 4 retries.

The unit as written targets the **dev-profile** stack, which is where Bento actually
runs on the operator's box. A `prod`-profile deployment needs its own unit pointed at
the production compose environment. `BentoStuckMessageSweepJob` is the equivalent
Sidekiq path and is deliberately left unwired: the guarantee already holds, and a
second trigger invites double-reaping.

## Common issues

**`/up` fails with `500`** — the app cannot reach the database or the schema
isn't migrated. Verify `DATABASE_URL` is the *application* role URL and that
`bin/db-prepare` ran as the migration-owner.

**`Permission denied for table` at runtime** — grants were never applied. Re-run
`bin/db-prepare` against the production database.

**Assets 404** — the image precompiles assets at build time; rebuild with
`--build` after changing the frontend.
