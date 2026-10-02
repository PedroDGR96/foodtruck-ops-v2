#!/usr/bin/env python3
"""Host-side music player for Bento.

WHY THIS EXISTS AS A SEPARATE HOST SERVICE
-----------------------------------------
Bento runs inside the `bentolocal-ops` container. mpv is NOT installed in that
container, so `Process.spawn("mpv", ...)` from inside it fails with ENOENT and
music can never start. The container does share the host network namespace, which
is how her TTS daemons are reachable -- so this is the same shape as
bento-tts.py / bento-kokoro.py: a tiny loopback HTTP service on the HOST that
owns the player process, called from the app.

THE CONSENT RULE, AND IT IS THE WHOLE POINT
--------------------------------------------
She may stop the music SHE started. Nothing else.

The obvious implementation is `pkill -f mpv`. That is host-wide: it matches every
mpv process on the machine, including a video Pedro is watching, and including
an mpv he started from his own terminal. It was in the committed version of
bento_music.rb. It happened to be unreachable while mpv was missing from the
container, but as soon as this daemon exists it is genuinely live, so the pid
is tracked and only that pid is signalled.

No pattern matching on process names. Not anywhere in this file.

Volume is deliberately not clamped. Pedro chooses his own ceiling; mpv.conf
sets volume=100 with volume-max=150. She gets the full range.
"""
import json
import os
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HOST = "127.0.0.1"

PLAYER = "mpv"

# Guard rail on the library itself. She sends a bare filename; this is the
# ceiling on how long a name may be before we refuse it.
MAX_NAME_CHARS = 255

AUDIO_EXTENSIONS = {".mp3", ".flac", ".m4a", ".ogg", ".opus", ".wav",
                    ".aac", ".wma", ".aiff", ".ape"}


class PlayerState:
    """The one player we own, and the only one we will ever stop.

    Single-threaded behind a lock. Two concurrent play requests must not leave
    an orphaned mpv behind, because an orphaned mpv is one she can no longer
    stop (its pid was never recorded) and only the operator can silence.
    """

    def __init__(self):
        self._lock = threading.Lock()
        self._proc = None
        self._path = None

    def snapshot(self):
        with self._lock:
            if self._proc is None:
                return None
            return {"pid": self._proc.pid, "path": str(self._path),
                    "running": self._proc.poll() is None}

    def _reap(self):
        """Clear our handle if the process already exited on its own."""
        if self._proc is not None and self._proc.poll() is not None:
            self._proc = None
            self._path = None

    def play(self, track_path):
        with self._lock:
            self._reap()
            if self._proc is not None:
                # One track at a time. Stopping our own previous process is
                # safe precisely because we know its pid.
                self._terminate(self._proc)
                self._proc = None
                self._path = None

            cmd = [PLAYER, "--no-video", "--really-quiet", str(track_path)]
            # start_new_session: our own process group, so stopping her track
            # cannot signal anything else in this session.
            proc = subprocess.Popen(
                cmd,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
            self._proc = proc
            self._path = track_path
            return proc.pid

    def stop(self):
        with self._lock:
            self._reap()
            if self._proc is None:
                return "nothing_of_ours_playing"
            pid = self._proc.pid
            try:
                self._terminate(self._proc)
            except ProcessLookupError:
                pass
            self._proc = None
            self._path = None
            return pid

    @staticmethod
    def _terminate(proc):
        """Signal HER process only. Never a pattern, never a name."""
        # Negative pid == the process group we created with start_new_session.
        # Scoped to what we spawned; touches nothing else on the machine.
        try:
            os.killpg(os.getpgid(proc.pid), 15)  # SIGTERM
        except (ProcessLookupError, PermissionError):
            try:
                proc.terminate()
            except ProcessLookupError:
                pass


STATE = PlayerState()


def resolve_root():
    return Path(os.environ.get(
        "BENTO_MUSIC_ROOT", str(Path.home() / "Músicas"))).expanduser()


def resolve_track(raw_name):
    """A bare filename inside the music root. Never a path.

    Rejecting any separator is what keeps this from becoming a traversal
    primitive: there is no input shape that reaches outside the root, because
    the only accepted shape is 'a name that cannot contain a slash'.
    """
    root = resolve_root()
    if not root.is_dir():
        raise LookupError("no_music_root")

    name = (raw_name or "").strip()
    if not name or len(name) > MAX_NAME_CHARS:
        raise LookupError("bad_name")
    if "/" in name or "\\" in name or name in (".", "..") or name.startswith("."):
        raise LookupError("not_a_bare_filename")

    candidate = root / name
    # realpath containment, not lexical. A symlink INSIDE the root pointing out
    # of it is rejected here even though the lexical prefix check passed.
    try:
        resolved = candidate.resolve(strict=True)
        resolved.relative_to(root.resolve(strict=True))
    except (OSError, ValueError):
        raise LookupError("outside_music_root")

    if resolved.suffix.lower() not in AUDIO_EXTENSIONS:
        raise LookupError("not_audio")
    if not resolved.is_file():
        raise LookupError("not_a_file")
    return resolved


def listing(filter_text=""):
    root = resolve_root()
    if not root.is_dir():
        return []
    needle = (filter_text or "").strip().lower()
    names = []
    for entry in root.iterdir():
        if not entry.is_file():
            continue
        if entry.suffix.lower() not in AUDIO_EXTENSIONS:
            continue
        if needle and needle not in entry.stem.lower():
            continue
        names.append(entry.name)
    names.sort(key=str.lower)
    return names


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split("?", 1)[0].rstrip("/")
        if path == "/health":
            self.respond(200, {"ok": True, "player": STATE.snapshot()})
            return
        if path == "/list":
            from urllib.parse import parse_qs, urlparse
            query = parse_qs(urlparse(self.path).query)
            self.respond(200, {"tracks": listing(query.get("filter", [""])[0])})
            return
        self.respond(404, {"error": "not found"})

    def do_POST(self):
        path = self.path.split("?", 1)[0].rstrip("/")
        if path != "/play":
            self.respond(404, {"error": "not found"})
            return
        payload = self.read_json()
        if payload is None:
            return
        try:
            track = resolve_track(payload.get("track", ""))
        except LookupError as exc:
            self.respond(404, {"error": str(exc)})
            return
        pid = STATE.play(track)
        self.respond(200, {"pid": pid, "track": track.name})

    def do_DELETE(self):
        path = self.path.split("?", 1)[0].rstrip("/")
        if path != "/play":
            self.respond(404, {"error": "not found"})
            return
        result = STATE.stop()
        if result == "nothing_of_ours_playing":
            self.respond(200, {"stopped": False})
        else:
            self.respond(200, {"stopped": True, "pid": result})

    def read_json(self):
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self.respond(400, {"error": "invalid content length"})
            return None
        if length <= 0:
            self.respond(400, {"error": "empty request"})
            return None
        body = self.rfile.read(length)
        if len(body) != length:
            self.respond(400, {"error": "incomplete request"})
            return None
        try:
            data = json.loads(body.decode("utf-8", "replace"))
        except ValueError:
            self.respond(400, {"error": "invalid json"})
            return None
        if not isinstance(data, dict):
            self.respond(400, {"error": "expected an object"})
            return None
        return data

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
        "port": int(value("--port", os.environ.get("MUSIC_PORT", "8140"))),
        "root": value("--root", os.environ.get("BENTO_MUSIC_ROOT", "")),
    }


def main():
    args = parse_args(sys.argv)

    if "--check" in sys.argv:
        root = resolve_root()
        player = None
        for candidate in ("/usr/bin/mpv", "/usr/local/bin/mpv"):
            if Path(candidate).is_file():
                player = candidate
                break
        print(json.dumps({
            "player": player,
            "root": str(root),
            "root_exists": root.is_dir(),
            "tracks": len(listing()),
        }, ensure_ascii=False))
        return 0 if player and root.is_dir() else 1

    server = ThreadingHTTPServer((HOST, args["port"]), Handler)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        # Never leave an mpv running when the service dies. Our own pid.
        STATE.stop()
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
