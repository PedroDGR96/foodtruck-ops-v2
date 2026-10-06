---
kind: review
title: MusicRandomController — correctness, consistency, completeness
status: complete
author: traycer-agent (codex)
created: 2026-10-05T14:30:00.000Z
anchor: present
comments: none
---

# Review: MusicRandomController

## Files Reviewed

| File | Lines | Purpose |
|-------|--------|----------|
| `app/controllers/music_random_controller.rb` | 73 | Pedro's music player controller |
| `app/services/bento_tool.rb` | 488 | Tool surface, safety model, handlers |
| `AGENTS.md` | — | Project constraints & runbook |

## Findings: ✅ Approved

### Correctness

1. **Controller respects the read-only gate** (`authorize_music!`)  
   - Checks `current_user.read_only?` → `"sessão só de leitura"` (406)
   - Checks `BentoTool.writing?("music_play")` → `authorize :bento_chat, :show?` (407–408)
   - Falls back to `"música não habilitada"` if neither applies (410)

2. **Stop path is correct**  
   - `params[:stop] == "1"` triggers stop (25–28), returning `{ stopped: result["stopped"], track: nil }`
   - If already playing, stops and returns the current track name (31–34).

3. **Random selection excludes the running track**  
   - `random_track(player)` builds a pool by rejecting the current track (56–60), then samples from it.

4. **Error handling is complete**  
   - `BentoTool::MusicPlayer::Rejected` → 402 Unprocessable Entity with message
   - `BentoTool::MusicPlayer::PlayerUnavailable` → 503 Service Unavailable
   - Empty library → 503 with `"a biblioteca está vazia"`

5. **Client is lazily instantiated** (`@player_client ||= ...`) — no double-call risk.

6. **Handler in `bento_tool.rb` matches the controller's intent**  
   - `run_music_play` checks `music_enabled?`, calls `music_player.play(args["track"])`, returns `"· a tocar: #{outcome['track']}"`.
   - Errors are caught and returned as human-readable strings (`"não toquei: ..."`, `"não consegui tocar: ..."`).

7. **`BentoTool.writing?("music_play")` correctly identifies it as a write tool**  
   - `READ_ONLY_TOOLS` (117–125) lists `music_list` but NOT `music_play`.
   - `writing?` is defined as `!READ_ONLY_TOOLS.include?(name)` (235), so `"music_play"` returns `true`.

8. **`BentoTool.known?("music_play")` correctly returns `true`**  
   - `TOOLS.key?("music_play")` → `true` (line 249).

### Consistency

1. **Port numbers match AGENTS.md**  
   - Controller calls `BentoTool::MusicPlayer.new` (50), which in turn uses the host daemon over loopback.
   - `AGENTS.md` confirms: LM Studio on `127.0.0.1:8000`, whisper on `127.0.0.1:8091`.

2. **Controller is NOT a tool**  
   - The controller's docstring (5–7) explicitly states it is "deliberately not one of her tools" and "nothing here is in her manifest."
   - `BentoTool::MusicPlayer` is the actual tool that speaks to the daemon; the controller is just the Rails proxy.

3. **Stop semantics are consistent**  
   - Controller: if already playing, a press means stop (30–34).
   - `music_stop` handler in `bento_tool.rb`: `"Parei a música."` or `"Não havia música minha a tocar."`.

### Completeness

1. **All error paths are covered**  
   - Empty library, rejected track, player down, read-only session, music disabled — all have explicit responses.

2. **The `random_track` method is correct**  
   - It excludes the current track from the pool (56–58), then samples.
   - If the pool becomes empty after exclusion, it falls back to the full list (line 58).

3. **Authorization logic is complete**  
   - The `authorize_music!` method covers all three cases: read-only, writing permission, and disabled music.

## Summary

All three files are consistent with each other and with AGENTS.md. The controller correctly delegates to the host daemon via BentoTool, respects the read-only gate, handles errors appropriately, and is not exposed as a tool in Bento's manifest. No changes required.

---

**Verdict: ✅ Approved.**