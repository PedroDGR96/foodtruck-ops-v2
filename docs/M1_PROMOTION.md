# M1 Promotion Readiness

Status: **ready for Pedro's explicit promotion confirmation**. This checklist does not authorize or perform promotion.

## Candidate identity

- Base/rollback commit: `285d147` (`feat: file-sharing uploads green — UUID record_id + RLS-safe tenancy`).
- Candidate: `285d147` plus the uncommitted M1-T1 through M1-T4 worktree changes in `m1-bento-live`.
- No candidate commit has been created. Preserve the worktree until Pedro approves promotion.
- Live `:4002`, its database, runtime diaries, identity files, containers, and services remain untouched.

## Safe gate evidence

The safe equivalent of `bin/ci` ran against the existing image and isolated `bentolocal_ops_test_t13` database. `bin/ci` was not run because it starts/rebuilds the compose stack.

```bash
docker run --rm --network bentolocal-ops_default -v "$PWD:/rails" -w /rails bentolocal-ops-web:latest bundle exec rubocop
docker run --rm --network bentolocal-ops_default -v "$PWD:/rails" -w /rails bentolocal-ops-web:latest bundle exec brakeman --no-pager
docker run --rm --network bentolocal-ops_default -v "$PWD:/rails" -w /rails \
  -e RAILS_ENV=test \
  -e DATABASE_URL='postgresql://app:app@db:5432/bentolocal_ops_test_t13?sslmode=require' \
  -e REDIS_URL='redis://redis:6379/1' \
  -e RAILS_MAX_THREADS=5 \
  -e FILE_WATCHER_POLLING=true \
  -e LISTEN_POLLING=true \
  -e VIPS_BLOCK_UNTRUSTED=1 \
  -e LANG=en_US.UTF-8 \
  bentolocal-ops-web:latest bundle exec rspec
git diff --check
```

Recorded result: **451 examples, 0 failures**, **99.62% overall coverage**, per-file coverage passed; RuboCop **210 files/no offenses**; Brakeman **0 security warnings**; diff check clean.

## Artifact and configuration checks

- `db/structure.sql` includes M1 migrations `20260924000000` through `20260924000003`, the long-term memory RLS policy, unique archive period index, `sync_sequence`, and its index.
- `compose.yml` exposes `STT_ENABLED` and `STT_URL`; the default remains disabled until explicitly enabled.
- `config/routes.rb` exposes `POST /v1/chat/transcribe` behind authentication.
- `config/application.rb` applies bounded request handling to `/v1/chat/transcribe` at 10 MB, with declared, missing-length, and chunked bodies rewound for downstream parsing.
- `bin/bento-whisper.py` binds only `127.0.0.1:8091`, bounds audio at 10 MB, validates model paths, falls back from a missing configured small model to base, and uses temporary directories with ffmpeg/whisper timeouts.
- `config/systemd/bento-whisper.service` is a user unit with `Restart=always`, `RestartSec=3`, localhost daemon, and local log output.
- `config/bento/stt.env.example` documents STT and small/base model paths.
- No cloud STT service or Web Speech dependency is used.

## Promotion gate

Do not merge, build, restart, migrate, or promote until Pedro explicitly confirms this checklist and the manual validation below.

1. Record the pre-promotion candidate and backup the live database/runtime artifacts according to the normal operator process.
2. Confirm the host has `ffmpeg`, `whisper-cli`, and the intended `ggml-small.bin` or `ggml-base.bin` model. Run the daemon check without starting a listener:

   ```bash
   python3 bin/bento-whisper.py --check
   ```

3. After approval, install the user unit and enable it only on the host, then verify it listens on `127.0.0.1:8091` and restarts after an intentional process failure. Keep the listener local-only.
4. STT is on by default in compose (`STT_ENABLED=1`). The app services run on the host network (the box's firewall drops container→host traffic), so `STT_URL` and `LM_STUDIO_URL` are the host loopback (`http://127.0.0.1:8091`, `http://127.0.0.1:8000`) — no `host.docker.internal` bridge. Leave `STT_ENABLED=0` if the host daemon is not ready.
5. Take the database backup, then run `bin/db-prepare` as `app_owner` for the four additive M1 migrations. Do not run migrations as the `app` role.
6. Build/restart only the approved candidate stack, then verify `/up`, migrations, RLS, and daemon connectivity.
7. Complete every PC and phone check below. Any failed check blocks promotion; restore the rollback point rather than debugging live.

## PC validation

Use the approved candidate endpoint and a disposable test business/data where possible. Do not put test data into the live sensitive-data business.

- [ ] Authenticate in the PC console and open the existing history.
- [ ] Send ordinary text and confirm the reply uses the 27B route when healthy.
- [ ] Exercise the approved 429 fixture/scenario and confirm fallback to the configured 9B chain; exercise the approved 502 fixture/scenario and confirm the same fallback. Do not stop or reconfigure the live engine solely for this check.
- [ ] Attach a small image through 📎, submit it, and confirm it is stored as a durable `BentoFile`, the request uses the 27B vision route, and the reply describes the image.
- [ ] Confirm recent recall includes a known test fact and that the bounded long-term archive section is present when a test archive exists.
- [ ] In an isolated/staging business with old test rows, run compaction once, confirm archive-before-prune, then run it again and confirm no duplicate archive or double-delete. Verify the sync watermark and `[sync]` loop break with a disposable diary.
- [ ] Enable STT, tap 🎤, stop the recording, verify the transcript appears in the composer for editing, then send it and confirm the normal persona/memory/fallback path answers it.
- [ ] Stop/restart the whisper user service and verify it comes back automatically before testing the mic again.

## Phone validation (4002 only)

The phone must not depend on PC-only `:3087` for any required behavior.

- [ ] Open `http://<host>:4002`, authenticate, and confirm the console/reconcile feed works over the phone network.
- [ ] Send text while the 27B is unavailable or rate-limited and confirm the phone receives the approved 9B fallback reply.
- [ ] Attach a camera image and a gallery image; submit each and confirm 27B vision response, durable marker, and no text-only fallback.
- [ ] Tap 🎤, grant microphone permission, record and stop, verify transcript insertion into the composer, edit if desired, and send through the normal chat flow.
- [ ] Disable the phone network path to `:3087` or otherwise confirm no request depends on it; all required phone checks must still pass through 4002.
- [ ] Confirm image, transcript, recall, and fallback behavior does not expose another tenant's data.

## Rollback

- Exact code rollback point: `285d147`.
- Before promotion, record the currently running image/container digest and database backup identifier.
- On failure, stop promotion and restore the prior code/image/container at the recorded point. Do not reset this worktree or delete the candidate without Pedro's approval.
- The four M1 migrations are additive. Prefer restoring the prior application image first; if schema reversal is required, use the recorded backup and migration-owner procedure rather than ad hoc SQL. The migration `down` paths are available for reviewed rollback only.
- Disable STT and stop the user daemon if it is implicated; do not touch unrelated runtime data.

## Known limitations

- STT requires host-installed/local `ffmpeg`, `whisper-cli`, and a local model; it is not a bundled model download.
- STT is manual-stop only: no wake word, always-on listening, speaker diarization, or live partial transcription.
- The daemon accepts bounded raw audio and returns a transcript; the client inserts text for editing and does not auto-send.
- LTM compaction depends on the local engine and preserves skipped months when summarization fails.
- Phone operation is intentionally 4002-only; `:3087` remains PC-only and is not a phone dependency.
- Promotion remains blocked until Pedro confirms both manual PC and phone validation checklists.
