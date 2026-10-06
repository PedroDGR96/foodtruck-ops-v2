#!/usr/bin/env python3
import io
import json
import os
import sys
import time
import wave
from argparse import ArgumentParser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import numpy as np

HOST = "127.0.0.1"
MAX_TEXT_CHARS = 4000
SAMPLE_RATE = 24000
# Kokoro hands back a healthy but quiet signal - around -5 dBFS on a typical
# line, where the Piper voices this replaces ran right up to full scale. The
# browser only multiplies by the user's volume slider, so without this the swap
# would quietly turn Bento's voice down. Match the old level instead.
TARGET_PEAK = 0.85
MAX_GAIN = 3.0
SILENCE_FLOOR = 0.02
# Kokoro is CPU-only here (the GPUs belong to the model fleet) and costs roughly
# 12ms per character, so a 2000-character reply takes ~28s to synthesize. The app
# waits 10s and then falls back to espeak, which would replace her voice with a
# robot on exactly the long replies where it matters most. So the daemon spends
# at most this much wall clock and speaks the leading sentences it managed. The
# first sentence is always spoken, however long it is.
TIME_BUDGET = 6.0
MAX_SPEAK_CHARS = 1200
SENTENCE_SPLIT = r"(?<=[.!?…])\s+"

LANG_CODES = {
    "a": "a",
    "b": "b",
    "e": "e",
    "f": "f",
    "p": "p",
    "z": "z",
}

PIPELINES = {}
VOICE = None
VOICE_NAME = ""


def pipeline_for(lang_code):
    if lang_code not in PIPELINES:
        from kokoro import KPipeline

        PIPELINES[lang_code] = KPipeline(lang_code=lang_code)
    return PIPELINES[lang_code]


def synthesize(text, lang_code, speed):
    kp = pipeline_for(lang_code)
    started = time.monotonic()
    chunks = []
    for _, _, audio in kp(
        text, voice=VOICE, speed=speed, split_pattern=SENTENCE_SPLIT
    ):
        chunks.append(np.asarray(audio))
        if len(chunks) > 1 and time.monotonic() - started > TIME_BUDGET:
            break
    if not chunks:
        raise RuntimeError("kokoro produced no audio")
    pcm = np.concatenate(chunks)[: MAX_SPEAK_CHARS * SAMPLE_RATE]
    pcm = np.clip(pcm, -1.0, 1.0)
    peak = float(np.max(np.abs(pcm)))
    # Only lift a real signal: amplifying near-silence would just blow up noise.
    if peak > SILENCE_FLOOR:
        pcm = pcm * min(TARGET_PEAK / peak, MAX_GAIN)
        pcm = np.clip(pcm, -1.0, 1.0)
    pcm_i16 = (pcm * 32767.0).astype("<i2")
    buffer = io.BytesIO()
    with wave.open(buffer, "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(2)
        wav.setframerate(SAMPLE_RATE)
        wav.writeframes(pcm_i16.tobytes())
    return buffer.getvalue()


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.rstrip("/") == "/health":
            payload = json.dumps({"ok": True, "model": VOICE_NAME, "engine": "kokoro"}).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            return
        self.respond(404, {"error": "not found"})

    def do_POST(self):
        if self.path.rstrip("/") != "/synthesize":
            self.respond(404, {"error": "not found"})
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self.respond(400, {"error": "invalid content length"})
            return
        if length <= 0:
            self.respond(400, {"error": "empty request"})
            return
        body = self.rfile.read(length)
        if len(body) != length:
            self.respond(400, {"error": "incomplete request"})
            return
        raw = body.decode("utf-8", "replace")
        content_type = self.headers.get("Content-Type", "").split(";", 1)[0].strip().lower()
        if content_type == "application/json":
            try:
                text = json.loads(raw).get("text", "")
            except ValueError:
                self.respond(400, {"error": "invalid json"})
                return
        elif content_type == "application/x-www-form-urlencoded":
            text = raw.split("text=", 1)[1].split("&", 1)[0] if "text=" in raw else ""
        else:
            self.respond(415, {"error": "json or form content type required"})
            return
        text = text.strip()
        if not text:
            self.respond(400, {"error": "empty text"})
            return
        if len(text) > MAX_TEXT_CHARS:
            self.respond(413, {"error": "text too long"})
            return
        try:
            wav = synthesize(text, LANG_CODES[VOICE[0]], SPEED)
        except Exception:
            self.respond(502, {"error": "synthesis failed"})
            return
        self.send_response(200)
        self.send_header("Content-Type", "audio/wav")
        self.send_header("Content-Length", str(len(wav)))
        self.end_headers()
        self.wfile.write(wav)

    def respond(self, status, body):
        payload = json.dumps(body).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, format_string, *args):
        sys.stderr.write("%s - %s\n" % (self.address_string(), format_string % args))


def main(argv):
    global VOICE, VOICE_NAME, SPEED
    parser = ArgumentParser()
    parser.add_argument("--port", type=int, default=int(os.environ.get("KOKORO_PORT", "8130")))
    parser.add_argument("--voice", default=os.environ.get("KOKORO_VOICE", "pf_dora"))
    parser.add_argument("--speed", type=float, default=1.0)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args(argv)

    VOICE = args.voice
    SPEED = args.speed
    VOICE_NAME = args.voice

    if VOICE[0] not in LANG_CODES:
        print(json.dumps({"error": f"unsupported voice: {VOICE}"}))
        return 1

    if args.check:
        try:
            import kokoro  # noqa: F401
        except ModuleNotFoundError:
            print(json.dumps({"kokoro": None}))
            return 1
        print(json.dumps({"kokoro": "ok", "voice": VOICE}))
        return 0

    pipeline_for(LANG_CODES[VOICE[0]])
    synthesize("Casa Bento online.", VOICE[0], SPEED)
    server = ThreadingHTTPServer((HOST, args.port), Handler)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))