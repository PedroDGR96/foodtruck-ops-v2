#!/usr/bin/env python3
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HOST = "127.0.0.1"
PORT = 8091
MAX_AUDIO_BYTES = 10 * 1024 * 1024
DEFAULT_MODEL = Path.home() / "Bento Local Builds/models/whisper/ggml-small.bin"
FALLBACK_MODEL = Path(
    os.environ.get(
        "WHISPER_FALLBACK_MODEL",
        str(Path.home() / "Bento Local Builds/models/whisper/ggml-base.bin"),
    )
).expanduser()


def model_path():
    configured = os.environ.get("WHISPER_MODEL")
    if configured:
        candidate = Path(configured).expanduser()
        return candidate if candidate.exists() else FALLBACK_MODEL
    if DEFAULT_MODEL.exists():
        return DEFAULT_MODEL
    return FALLBACK_MODEL


def dependency_status():
    ffmpeg = shutil.which(os.environ.get("FFMPEG_BIN", "ffmpeg"))
    whisper = shutil.which(os.environ.get("WHISPER_CLI", "whisper-cli"))
    model = model_path()
    return ffmpeg, whisper, model


def transcribe(audio):
    ffmpeg, whisper, model = dependency_status()
    if not ffmpeg or not whisper or not model.exists():
        raise RuntimeError("ffmpeg, whisper-cli, or whisper model is unavailable")

    with tempfile.TemporaryDirectory(prefix="bento-whisper-") as directory:
        source = Path(directory) / "recording.input"
        normalized = Path(directory) / "recording.wav"
        source.write_bytes(audio)
        subprocess.run(
            [ffmpeg, "-nostdin", "-i", str(source), "-ar", "16000", "-ac", "1", "-f", "wav", str(normalized)],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            timeout=60,
        )
        result = subprocess.run(
            [
                whisper,
                "-m",
                str(model),
                "-l",
                "pt",
                "-t",
                str(max(1, os.cpu_count() or 1)),
                "-np",
                "-f",
                str(normalized),
            ],
            check=True,
            capture_output=True,
            text=True,
            timeout=120,
        )

    lines = [line.strip() for line in result.stdout.splitlines() if line.strip()]
    lines = [re.sub(r"^\[[^\]]+\]\s*", "", line).strip() for line in lines]
    return "\n".join(line for line in lines if line).strip()


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path != "/inference":
            self.respond(404, {"error": "not found"})
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self.respond(400, {"error": "invalid content length"})
            return
        if length <= 0:
            self.respond(400, {"error": "empty audio"})
            return
        if length > MAX_AUDIO_BYTES:
            self.respond(413, {"error": "audio too large"})
            return
        content_type = self.headers.get("Content-Type", "").split(";", 1)[0].strip().lower()
        if not content_type.startswith("audio/"):
            self.respond(415, {"error": "audio content type required"})
            return
        audio = self.rfile.read(length)
        if len(audio) != length:
            self.respond(400, {"error": "incomplete audio"})
            return
        try:
            self.respond(200, {"text": transcribe(audio)})
        except (OSError, subprocess.SubprocessError, RuntimeError):
            self.respond(502, {"error": "transcription failed"})

    def respond(self, status, body):
        payload = json.dumps(body).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, format_string, *args):
        sys.stderr.write("%s - %s\n" % (self.address_string(), format_string % args))


def main():
    if "--check" in sys.argv:
        ffmpeg, whisper, model = dependency_status()
        print(json.dumps({"ffmpeg": ffmpeg, "whisper_cli": whisper, "model": str(model), "model_exists": model.exists()}))
        return 0 if ffmpeg and whisper and model.exists() else 1
    server = ThreadingHTTPServer((HOST, PORT), Handler)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
