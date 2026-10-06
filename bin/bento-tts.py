#!/usr/bin/env python3
import io
import json
import os
import sys
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from piper import PiperVoice

HOST = "127.0.0.1"
MAX_TEXT_CHARS = 4000

VOICE = None
MODEL_NAME = ""


def synthesize(voice, text):
    chunks = list(voice.synthesize(text))
    if not chunks:
        raise RuntimeError("piper produced no audio")
    rate = chunks[0].sample_rate
    channels = chunks[0].sample_channels
    pcm = b"".join(chunk.audio_int16_bytes for chunk in chunks)
    buffer = io.BytesIO()
    with wave.open(buffer, "wb") as wav:
        wav.setnchannels(channels)
        wav.setsampwidth(2)
        wav.setframerate(rate)
        wav.writeframes(pcm)
    return buffer.getvalue()


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.rstrip("/") == "/health":
            payload = json.dumps({"ok": True, "model": MODEL_NAME}).encode("utf-8")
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
            wav = synthesize(VOICE, text)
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


def parse_args(argv):
    def value(flag, default):
        for index, arg in enumerate(argv):
            if arg == flag and index + 1 < len(argv):
                return argv[index + 1]
        return default

    return {
        "port": int(value("--port", os.environ.get("TTS_PORT", "8123"))),
        "model": Path(value("--model", os.environ.get("PIPER_MODEL", str(Path.home() / "piper-tts/voices/pt_BR-faber-medium.onnx")))).expanduser(),
        "config": Path(value("--config", os.environ.get("PIPER_CONFIG", str(Path.home() / "piper-tts/voices/pt_BR-faber-medium.onnx.json")))).expanduser(),
    }


def main():
    global VOICE, MODEL_NAME
    args = parse_args(sys.argv)
    MODEL_NAME = args["model"].name
    if "--check" in sys.argv:
        try:
            import piper  # noqa: F401
        except ModuleNotFoundError:
            print(json.dumps({"piper": None}))
            return 1
        payload = json.dumps(
            {
                "piper": "ok",
                "model": str(args["model"]),
                "model_exists": args["model"].exists(),
                "config": str(args["config"]),
                "config_exists": args["config"].exists(),
            }
        )
        print(payload)
        return 0 if args["model"].exists() and args["config"].exists() else 1
    VOICE = load_voice(args["model"], args["config"])
    server = ThreadingHTTPServer((HOST, args["port"]), Handler)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


def load_voice(model_path, config_path):
    return PiperVoice.load(str(model_path), str(config_path))


if __name__ == "__main__":
    raise SystemExit(main())