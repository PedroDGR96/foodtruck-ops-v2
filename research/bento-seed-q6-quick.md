---
kind: spec
title: "Seed Q3/Q5 - runtime answer"
---

## Q3 - platform floor (minimum engine for IQ2_XS + vision+mmproj)
- Linux: Strata (container/native) pinned glibc - proven. 
- Windows: WSL2 preferred (matches glibc). Native llama.cpp (llama-server) acceptable fallback if WSL2 unavailable; must support gguf IQ2_XS + mmproj + vision CPU path. 
- Mac: Metal + llama.cpp (llama-server) - Strata binary not assumed for gfx non-906; gguf weights fine. 
- Android: Termux + llama.cpp (llama-server) minimal if on-device feasible. 

Remote-engine-on-LAN: VALID as first-class for Android (don't force Postgres+engine on-device). Seed can point to `http://<lan-host>:8080` (Strata or llama.cpp) with same model identity; manifest must include endpoint+model+checksum. Also valid fallback for low-VRAM devices.

Needs to measure: VRAM/CPU per OS, mmproj load, vision CPU encoder overhead, Strata vs llama.cpp parity (IQ2_XS) on target, LAN RTT/throughput (Android remote), available disk for weights.

## Q5 - road daemon (:3087) attach without rewriting SELF
Road daemon is part of Bento runtime (phone path, diary on runtime mount). Prefer: include road config in seed (not binary blob), reattach after becoming her - do NOT start road during identity bootstrap before SELF/DB verified.

To not rewrite SELF: 
- treat road as external service attached post-auth/identity load; never let road mutate bento-self.md/memory on first attach
- identity bootstrap reads only (no writes); SELF content-addressed (hash) - road attach must not change hashed files
- attach via config/endpoint (port 3087), runtime mount paths preserved; connection state separate from identity
- fail-closed if attach would require writing identity files

Road is part of "become Bento again" (phone path) - reattach after identity verification. Console-only insufficient.
