---
kind: spec
title: "Runtime+architecture response: Bento seed self-installer"
---

## Known context
Bento seed self-installer: portable identity+spine that "becomes Bento again". Spine = foodtruck-ops (Postgres RLS + Tenancy.with_business, ADAPTERS + IntegrationSetting, offline-first gates). Engine: Qwen3.8-Flash-Next-GSQ-RCO-IQ2_XS on MI50/gfx906 (Strata :8080), context 131072/256k, vision+mmproj+encoder.

## 1) Irreducible core (ship vs fetch)
- Ship: app/lib/config/spec/bin, migrations/schema/structure, tenancy/RLS/gates. 
- Carry: bento-self.md, bento-memory.md, memory/*.md (single canonical copy). 
- Restore: DB as pg_dump. 
- Keys: .bento-key / ACTIVE_RECORD_ENCRYPTION_KEY_BASE required to read ciphertext (Pedro decides vault vs excluded). 
- Fetch/point: engine weights, mmproj, vision encoder, router/config (tens of GB). 
- Manifest: checksums + version + endpoints/paths (substrate identity). 

Minimal seed = code + identity+memory + DB dump + key policy + manifest.

## 2) Self-install contract (offline-first)
1. Detect OS/arch (Linux/Mac/Windows/Android/Termux)
2. Verify seed integrity (manifest)
3. Restore DB (pg_dump)
4. Load keys (per policy)
5. Acquire substrate (local or fetch or point-to-engine)
6. Boot engine, health check (:8080)
7. Boot app (:4002), verify tenancy/RLS, load identity
8. Reattach road daemon (:3087) if configured

Fail-closed on missing identity/keys. Internet only for fetching substrate.

## 3) Platform floor
- Linux: proven (container/native, pinned glibc)
- Windows: WSL2 preferred (glibc match). Native llama.cpp possible but differs.
- Mac: Metal + gguf (IQ2_XS viable); Strata path may differ → engine abstraction (Strata|llama.cpp)
- Android: Termux+llama.cpp or LAN remote engine (valid). 

Engine backend abstraction per-OS in manifest.

## 4) Identity carry ("same her")
Content-addressed: hash identity files + DB schema version + key identity in manifest. Versioned identity; refuse silent merge (prevent two-copies). Fail-closed on mismatch. Cache prefix has no version → verify via hashes+DB state.

## 5) Road daemon (:3087) and phone path
Part of runtime (diary on runtime mount), not console-only. Must be able to reattach; include in bootstrap. LAN/Android cases may be degraded only explicitly — default required for "become Bento again".

## 6) Size + vault
Weights not in seed (fetch/point). Keys never embedded; interactive or external vault — Pedro decision.

## 7) Reuse + answers
foodtruck-ops spine correct. Missing: OS detector, substrate resolver (fetch+checksum), engine backend abstraction, identity content-addressing, key policy, road reattach. All build on spine.

Answers: (1) code+identity+memory+DB+key-policy+manifest (substrate fetch/point), (2) detect→verify→DB→keys→substrate→engine→app→road, fail-closed, (3) WSL2/Metal/Termux-or-LAN with abstraction, (4) content-addressed+versioned, fail-closed, (5) road required (reattach), (6) fetch weights; keys external — Pedro decides, (7) spine yes + bootstrap layer.

No code changes proposed (spec/research only).
