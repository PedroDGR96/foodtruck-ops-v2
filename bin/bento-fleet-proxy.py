#!/usr/bin/env python3
"""OpenAI-compatible fleet proxy for the Traycer Bento agent.

Mirrors LmStudio::FallbackClient (lib/lm_studio/fallback_client.rb): the 27B is
asked first, and a retryable refusal (429 / 502 / 503, or an unreachable
upstream) is retried once per spare model, in order, with the model field
swapped. bento-road-3087.py carries the same chain, but it also splices the
phone system block and the diary recall into every request and speaks the
reply, so the Traycer surface needs its own wrapper.

That chain alone is not enough here. The Hermes router queues instead of
refusing, so a busy 27B answers late rather than with 503, and a refusal from
the chain is rare - the cost shows up as a request that waits minutes. So the
engine also gets two guards, both off in the default arguments and enabled by
the unit file: `--engine-servers` sends the request straight to a spare when
every box holding the 27B is already at max_concurrency, and `--engine-wait`
gives up on the engine when it has not produced a first byte inside the budget.
The wait is bounded but the generation is not: once bytes arrive the socket is
relaxed, because a long answer is fine and the waiting is what hurts.

Unlike the road daemon this proxy is deliberately inert: it never touches the
messages, never speaks, never remembers. Its other job is keeping the 27B's
reasoning out of the answer - the engine returns `reasoning_content` on every
message, which is the thinking that used to spill into Bento's replies.
"""
import argparse
import http.client
import json
import os
import socket
import sys
import threading
import time
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOST = "127.0.0.1"
UPSTREAM = os.environ.get("BENTO_PROXY_UPSTREAM", "http://127.0.0.1:8000")
ENGINE_MODEL = os.environ.get(
    "BENTO_ENGINE_MODEL", "qwen3.8-27b-uncensored-hauhaucs-aggressive-mtp"
)
# Same retry set as FallbackClient::RETRYABLE_STATUSES.
RETRYABLE_STATUSES = (429, 502, 503)
# Same order as FallbackClient::DEFAULT_FALLBACK_MODELS. The Hermes router
# already places each of these on the right box, so one upstream URL covers
# the whole chain.
FALLBACK_MODELS = (
    # Order is spare capacity, not preference. The nvfp4 sits on a box with
    # room for two, while the distill shares a box that allows one and is
    # usually already busy - so a stall that put the distill first cost an
    # extra failing hop (502 at the concurrency limit) before reaching a
    # spare that could actually answer.
    "qwen3.8-9b-heretic-uncensored-nvfp4",
    "qwen3.8-9b-distill-uncensored-heretic",
)
REASONING_KEYS = ("reasoning_content", "reasoning", "thinking")
OPEN = "<think>"
CLOSE = "</think>"
UPSTREAM_TIMEOUT = 900

STATS = {
    "requests": 0,
    "fallbacks": 0,
    "engine_skipped": 0,
    "stalls": 0,
    "last_model": None,
    "last_fallback": None,
    "last_skip": None,
    "last_stall": None,
    "client_gave_up": 0,
    "last_client_gave_up": None,
    "empty_answers": 0,
    "last_empty": None,
    "spares_skipped": 0,
    "last_skipped_spare": None,
}


# ---------------------------------------------------------------------------
# Spare health
#
# .85 is expected to shut down without warning and be unreachable for a while.
# Without memory of that, putting it first in FALLBACK_MODELS means every single
# request pays a failed hop to a dead box before reaching .245 -- and a spare is
# given no wait budget (only `engine_model` gets one), so it waits the full
# UPSTREAM_TIMEOUT. The order that is correct when every box is up becomes the
# worst order precisely when a box is down.
#
# Mirrors the Rails FallbackClient's SpareHealth: a hard failure skips the box for
# TTL seconds, a BUSY status skips it only for BUSY_TTL, and a success forgets
# everything so a recovered box is picked up with no restart and no edit. Busy is
# not down -- 429/503 means alive with no free slot, which heals in seconds.
#
# Unlike Rails there is no probe: the answer comes from real requests, which is
# both free and fresher than any liveness check could be.
SPARE_FAILURE_TTL = 60
SPARE_BUSY_TTL = 5
SPARE_BUSY_STATUSES = (429, 503)

_SPARE_HEALTH = {}
_SPARE_HEALTH_LOCK = threading.Lock()


def spare_usable(model):
    """False only while a recent failure says this box is not worth asking."""
    with _SPARE_HEALTH_LOCK:
        entry = _SPARE_HEALTH.get(model)
        if entry is None:
            return True
        if time.monotonic() - entry["at"] >= entry["ttl"]:
            # Expired. Forget it so the dict cannot grow without bound.
            del _SPARE_HEALTH[model]
            return True
    return False


def record_spare_failure(model, status=None):
    """`busy` covers both a concurrency answer and a stall: alive, just full."""
    busy = status in SPARE_BUSY_STATUSES or status is None
    with _SPARE_HEALTH_LOCK:
        _SPARE_HEALTH[model] = {
            "at": time.monotonic(),
            "ttl": SPARE_BUSY_TTL if busy else SPARE_FAILURE_TTL,
            "status": status,
        }


def note_spare_success(model):
    with _SPARE_HEALTH_LOCK:
        _SPARE_HEALTH.pop(model, None)


def usable_attempts(attempts, engine):
    """Drop spares a recent failure marked unusable -- but never below one.

    The engine is never dropped: this exists to skip spares, and a stale verdict
    must not be able to wedge the only model still up. If filtering would empty
    the chain, try everything anyway, which is what the Rails side does too.
    """
    keep = [m for m in attempts if m == engine or spare_usable(m)]
    if not keep or len(keep) == len(attempts):
        return attempts

    skipped = [m for m in attempts if m not in keep]
    STATS["spares_skipped"] += len(skipped)
    STATS["last_skipped_spare"] = skipped
    return keep


class UpstreamError(Exception):
    def __init__(self, status, headers, body):
        super().__init__("upstream %s" % status)
        self.status = status
        self.headers = headers
        self.body = body


class UpstreamStalled(Exception):
    """No first byte inside the wait budget, so the model is not going to answer."""


def has_image(messages):
    for message in messages:
        if not isinstance(message, dict):
            continue
        content = message.get("content")
        if not isinstance(content, list):
            continue
        for part in content:
            if isinstance(part, dict) and part.get("type") == "image_url":
                return True
    return False


def partial_tag_len(text):
    """Length of a trailing <think> prefix, held back until the next delta."""
    for size in range(min(len(OPEN) - 1, len(text)), 0, -1):
        if text.endswith(OPEN[:size]):
            return size
    return 0


def clean_message_text(text, state):
    """Drop <think> spans from a text stream, holding back across deltas."""
    if not isinstance(text, str):
        return text
    buffer = state["pending"] + text
    state["pending"] = ""
    kept = []
    index = 0
    while index < len(buffer):
        if state["in_think"]:
            end = buffer.find(CLOSE, index)
            if end < 0:
                index = len(buffer)
                break
            index = end + len(CLOSE)
            state["in_think"] = False
            continue
        start = buffer.find(OPEN, index)
        if start < 0:
            hold = partial_tag_len(buffer[index:])
            kept.append(buffer[index : len(buffer) - hold])
            index = len(buffer) - hold
            break
        kept.append(buffer[index:start])
        index = start + len(OPEN)
        state["in_think"] = True
    state["pending"] = buffer[index:] if index < len(buffer) else ""
    return "".join(kept)


def clean_json_body(raw):
    try:
        payload = json.loads(raw.decode("utf-8"))
    except (ValueError, UnicodeDecodeError):
        return raw
    if not isinstance(payload, dict):
        return raw
    for choice in payload.get("choices") or []:
        if not isinstance(choice, dict):
            continue
        for key in REASONING_KEYS:
            choice.pop(key, None)
        message = choice.get("message")
        if isinstance(message, dict):
            for key in REASONING_KEYS:
                message.pop(key, None)
            if isinstance(message.get("content"), str):
                state = {"in_think": False, "pending": ""}
                message["content"] = clean_message_text(message["content"], state)
    return json.dumps(payload).encode("utf-8")


def clean_sse_line(line, state):
    stripped = line.strip()
    if not stripped.startswith(b"data:"):
        return line
    body = stripped[len(b"data:") :].strip()
    if not body or body == b"[DONE]":
        return line
    try:
        event = json.loads(body)
    except ValueError:
        return line
    if not isinstance(event, dict):
        return line
    for key in REASONING_KEYS:
        event.pop(key, None)
    for choice in event.get("choices") or []:
        if not isinstance(choice, dict):
            continue
        for key in REASONING_KEYS:
            choice.pop(key, None)
        delta = choice.get("delta")
        if isinstance(delta, dict):
            if delta.get("tool_calls"):
                state["tool"] = True
            for key in REASONING_KEYS:
                delta.pop(key, None)
            if isinstance(delta.get("content"), str):
                delta["content"] = clean_message_text(delta["content"], state)
                if delta["content"]:
                    state["said"] = True
    return b"data: " + json.dumps(event).encode("utf-8") + b"\n"


def parse_args(argv):
    parser = argparse.ArgumentParser(description="Bento fleet proxy for Traycer")
    parser.add_argument("--port", type=int, default=int(os.environ.get("BENTO_PROXY_PORT", "8002")))
    parser.add_argument("--upstream", default=UPSTREAM)
    parser.add_argument("--engine-model", default=ENGINE_MODEL)
    parser.add_argument(
        "--fallback-models",
        default=",".join(FALLBACK_MODELS),
        help="comma-separated spare model ids, tried in order",
    )
    parser.add_argument(
        "--engine-servers",
        default="",
        help="comma-separated router server names that host the engine model; "
        "when all of them are at max_concurrency a spare answers straight away",
    )
    parser.add_argument(
        "--engine-wait",
        type=float,
        default=0.0,
        help="seconds the engine may take to start answering before a spare is "
        "used instead; 0 waits as long as it takes",
    )
    return parser.parse_args(argv)


def main():
    args = parse_args(sys.argv[1:])
    chain = [m.strip() for m in args.fallback_models.split(",") if m.strip()]
    engine_servers = [s.strip() for s in args.engine_servers.split(",") if s.strip()]

    def engine_saturated():
        """True when every box holding the engine is already at its slot limit.

        The Hermes router queues instead of refusing, so a busy 27B never
        answers 503 - it just answers late. Counting the engine boxes up front
        is what turns Bento's "spare when the primary is busy" into something
        a request can act on, instead of waiting behind the phone's queue.
        """
        if not engine_servers:
            return False
        try:
            with urllib.request.urlopen(args.upstream + "/health", timeout=3) as health:
                servers = (json.loads(health.read()) or {}).get("servers") or {}
        except Exception:
            return False
        watched = [servers[name] for name in engine_servers if name in servers]
        if not watched:
            return False
        return all(
            entry.get("active_requests", 0) >= entry.get("max_concurrency", 1)
            for entry in watched
        )

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def read_body(self):
            length = int(self.headers.get("Content-Length") or 0)
            return self.rfile.read(length) if length else b""

        def open_upstream(self, body, wait):
            """Send the request and return (connection, response).

            `wait` bounds the wait for the response to start - connect plus
            status line plus the first body byte, since the router holds a
            request until a slot frees and the body of a non-streaming reply
            only begins once the answer is finished. `wait` of 0 means no
            bound. The caller relaxes the socket to UPSTREAM_TIMEOUT as soon as
            bytes arrive, so a long generation is never cut short.
            """
            parts = urllib.parse.urlsplit(args.upstream)
            timeout = wait or UPSTREAM_TIMEOUT
            connection = http.client.HTTPConnection(
                parts.hostname, parts.port or 80, timeout=timeout
            )
            try:
                connection.request(
                    self.command,
                    self.path,
                    body=body if body else None,
                    headers={"Content-Type": "application/json"},
                )
                response = connection.getresponse()
            except (socket.timeout, TimeoutError) as error:
                connection.close()
                raise UpstreamStalled("no response in %ss" % wait) from error
            except Exception as error:
                connection.close()
                raise UpstreamError(
                    502, [("Content-Type", "text/plain")], str(error).encode()
                ) from error
            if response.status in RETRYABLE_STATUSES:
                with response:
                    headers = [
                        ("Content-Type", response.getheader("Content-Type", "application/json"))
                    ]
                    body = response.read()
                connection.close()
                raise UpstreamError(response.status, headers, body)
            return connection, response

        @staticmethod
        def relax(connection):
            if connection is not None and connection.sock is not None:
                connection.sock.settimeout(UPSTREAM_TIMEOUT)

        def read_first(self, connection, response, budget):
            """First body byte, inside what is left of the wait budget.

            The budget covers the whole wait for the answer to start, not this
            read alone, so a status line that took its time still leaves the
            remainder. Once bytes exist the socket is relaxed, because a long
            generation is fine - it is the waiting that hurts.
            """
            if budget:
                connection.sock.settimeout(max(0.0, budget))
            try:
                chunk = response.read1(65536)
            except (socket.timeout, TimeoutError) as error:
                raise UpstreamStalled("no first byte in budget") from error
            self.relax(connection)
            return chunk

        def send_buffered(self, status, headers, body, model):
            try:
                self.send_response(status)
                for key, value in headers:
                    if key.lower() in ("transfer-encoding", "connection", "content-length"):
                        continue
                    self.send_header(key, value)
                self.send_header("Content-Length", str(len(body)))
                self.send_header("X-Bento-Model", model or "-")
                self.end_headers()
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                # The client gave up first. It is not our problem to report,
                # except that the *timing* of it is the whole diagnosis.
                self.client_gave_up()
                self.close_connection = True

        def send_stream(self, response, model, first=b""):
            state = {"in_think": False, "pending": "", "said": False, "tool": False}
            buffer = b""
            try:
                self.send_response(200)
                self.send_header("Content-Type", response.headers.get("Content-Type", "text/event-stream"))
                self.send_header("Cache-Control", "no-cache")
                self.send_header("X-Bento-Model", model or "-")
                self.send_header("Connection", "close")
                self.end_headers()
                if first:
                    buffer += first
                while True:
                    while b"\n" in buffer:
                        line, buffer = buffer.split(b"\n", 1)
                        self.wfile.write(clean_sse_line(line, state) + b"\n")
                    self.wfile.flush()
                    chunk = response.read1(65536)
                    if not chunk:
                        break
                    buffer += chunk
                if buffer:
                    self.wfile.write(clean_sse_line(buffer, state))
                if state["pending"] and not state["in_think"]:
                    self.wfile.write(
                        b'data: {"choices":[{"delta":{"content":'
                        + json.dumps(state["pending"]).encode("utf-8")
                        + b"}}]}\n\n"
                    )
                self.wfile.flush()
                if not (state["said"] or state["pending"] or state["tool"]):
                    # The engine answered with literally nothing to show: no
                    # words, no tool call, just reasoning we filtered away.
                    # Bento's turn then ends in silence with no clue why, so
                    # say it out loud instead of losing it.
                    STATS["empty_answers"] += 1
                    STATS["last_empty"] = model
                    self.log_message(
                        "%s answered with nothing but filtered reasoning - "
                        "this turn ends in silence",
                        model,
                    )
            except (BrokenPipeError, ConnectionResetError):
                self.client_gave_up()
            finally:
                self.close_connection = True

        def do_GET(self):
            if self.path.rstrip("/") in ("", "/health"):
                return self.send_buffered(
                    200,
                    [("Content-Type", "application/json")],
                    json.dumps(
                        {
                            "ok": True,
                            "upstream": args.upstream,
                            "engine_model": args.engine_model,
                            "fallback_models": chain,
                            "engine_servers": engine_servers,
                            "engine_wait": args.engine_wait,
                            "retryable_statuses": list(RETRYABLE_STATUSES),
                            "stats": STATS,
                        }
                    ).encode("utf-8"),
                    None,
                )
            return self.forward(self.read_body())

        def client_gave_up(self):
            """The caller hung up before we finished answering.

            Bento's real caller is opencode, and it has a patience of its own
            that we cannot see from here. If our wait budget is longer than
            that patience we hand back a perfectly good answer to nobody, and
            Bento's turn ends in silence with nothing in the log to explain it.
            So the moment a client leaves early, say how long it stayed.

            Only for a forwarded request. `_started` is set in forward(), and the
            /health path in do_GET calls send_buffered without ever setting it.
            There is no wait to report and no budget such a caller could have
            exceeded, so counting it would blame the engine for a probe that
            simply disconnected -- and the whole value of this line is that the
            number is true.
            """
            started = getattr(self, "_started", None)
            if started is None:
                return

            waited = time.monotonic() - started
            STATS["client_gave_up"] += 1
            STATS["last_client_gave_up"] = round(waited, 1)
            self.log_message(
                'client left after %.1fs - our budget is %ss, so the answer '
                "arrived too late to be used",
                waited,
                args.engine_wait,
            )

        def do_POST(self):
            return self.forward(self.read_body())

        def forward(self, body):
            STATS["requests"] += 1
            started = time.monotonic()
            self._started = started
            streaming = False
            payload = None
            is_chat = self.path.split("?", 1)[0].rstrip("/").endswith("/v1/chat/completions")
            if is_chat and body:
                try:
                    payload = json.loads(body)
                except ValueError:
                    return self.send_buffered(
                        400,
                        [("Content-Type", "application/json")],
                        json.dumps({"error": "invalid JSON"}).encode("utf-8"),
                        None,
                    )
                streaming = bool(payload.get("stream"))
                # Bento's thinking is not part of her answer. The 27B template
                # ignores enable_thinking, but honours reasoning_effort, and
                # "none" makes it answer straight away - so the tokens it used
                # to spend thinking go to the reply instead. The clean pass
                # below stays as the backstop for engines that think anyway.
                payload.setdefault("reasoning_effort", "none")
                body = json.dumps(payload).encode("utf-8")
                # The chain is a 27B concern: an explicitly chosen spare is
                # answered as asked, and vision needs the 27B because the
                # text-only spares cannot see an image.
                eligible = (
                    payload.get("model") == args.engine_model
                    and not has_image(payload.get("messages") or [])
                )
                chain_now = chain if eligible else []
                if chain_now and engine_saturated():
                    # The engine is full, so start at the spares instead of
                    # queueing behind it.
                    attempts = list(chain_now)
                    STATS["engine_skipped"] += 1
                    STATS["last_skip"] = args.engine_model
                else:
                    attempts = [args.engine_model] + chain_now
            else:
                attempts = [None]
            attempts = usable_attempts(attempts, args.engine_model)
            for index, model in enumerate(attempts):
                if payload is not None and model != attempts[0]:
                    body = json.dumps(dict(payload, model=model)).encode("utf-8")
                # The wait budget is for the engine only. A spare that took
                # longer than the budget is simply slow, and a request that
                # already has a slow answer coming keeps it.
                budget = 0.0
                if args.engine_wait and model == args.engine_model:
                    budget = max(0.0, args.engine_wait - (time.monotonic() - started))
                connection = None
                try:
                    connection, response = self.open_upstream(
                        body, budget if budget else 0
                    )
                    first = self.read_first(connection, response, budget)
                except UpstreamStalled:
                    if connection is not None:
                        connection.close()
                    record_spare_failure(model)
                    if index < len(attempts) - 1:
                        STATS["stalls"] += 1
                        STATS["last_stall"] = {
                            "model": model,
                            "waited": args.engine_wait if budget else None,
                            "after": "no answer",
                        }
                        STATS["fallbacks"] += 1
                        STATS["last_fallback"] = {
                            "from": model,
                            "to": attempts[index + 1],
                            "status": "stall",
                        }
                        continue
                    return self.send_buffered(
                        504,
                        [("Content-Type", "application/json")],
                        json.dumps({"error": "model did not answer in time"}).encode(),
                        model,
                    )
                except UpstreamError as error:
                    if error.status in RETRYABLE_STATUSES:
                        record_spare_failure(model, error.status)
                    else:
                        note_spare_success(model)
                    if error.status in RETRYABLE_STATUSES and index < len(attempts) - 1:
                        STATS["fallbacks"] += 1
                        STATS["last_fallback"] = {
                            "from": attempts[index],
                            "to": attempts[index + 1],
                            "status": error.status,
                        }
                        continue
                    return self.send_buffered(error.status, error.headers, error.body, model)
                note_spare_success(model)
                if streaming:
                    STATS["last_model"] = model
                    return self.send_stream(response, model, first)
                with response:
                    status = response.status
                    headers = response.getheaders()
                    clean = clean_json_body(first + response.read())
                STATS["last_model"] = model
                return self.send_buffered(status, headers, clean, model)
            return self.send_buffered(
                502, [("Content-Type", "application/json")], json.dumps({"error": "no upstream answered"}).encode(), None
            )

        def log_message(self, format_string, *args):
            sys.stderr.write("%s - %s\n" % (self.address_string(), format_string % args))

    server = ThreadingHTTPServer((HOST, args.port), Handler)
    print(
        "bento fleet proxy on %s:%d -> %s (engine %s, chain %s)"
        % (HOST, args.port, args.upstream, args.engine_model, " -> ".join(chain) or "none"),
        flush=True,
    )
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
