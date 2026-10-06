import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import vm from "node:vm";

const source = readFileSync(new URL("../../app/javascript/controllers/bento_chat_controller.js", import.meta.url), "utf8")
  .replace(/^import .*\n/m, "")
  .replace("export default class extends Controller", "class BentoChatController extends Controller");

const context = vm.createContext({
  Controller: class {},
  AbortController,
  console,
  document: { querySelector: () => null, createElement: () => ({}) },
  navigator: { mediaDevices: { getUserMedia: () => new Promise(() => {}) } },
  setInterval: () => 0,
  clearInterval: () => {},
  clearTimeout,
  fetch: async () => { throw new Error("fetch should be stubbed per test"); },
  setTimeout,
  window: {
    AbortController,
    localStorage: { getItem() { return null; }, setItem() {}, values: {} }
  }
});
vm.runInContext(`${source}\nthis.BentoChatController = BentoChatController`, context);
const Controller = context.BentoChatController;

function harness(overrides = {}) {
  const h = Object.create(Controller.prototype);
  Object.assign(h, {
    covert: false,
    requestTimeoutMs: 120000,
    consoleLine(text, cls = "") { h.lines.push([text, cls]); },
    lines: []
  }, overrides);
  return h;
}

test("/status prints build, business, upstream health and pending count", async () => {
  context.fetch = async () => ({
    ok: true,
    json: async () => ({
      build: "abc1234", business: "Bento Local", pending: 2, up: "3/3", missing: [], stt: true, tts: true,
      upstream: [ { model: "primary", host: "http://localhost:1234", up: true } ]
    })
  });
  const h = harness();

  await h.fetchStatus();

  assert.match(h.lines[0][0], /build abc1234 · Bento Local · upstream 3\/3 · 2 na fila/);
  assert.equal(h.lines[0][1], "out");
});

test("/status prints the per-target chain with up/down markers and feature toggles", async () => {
  context.fetch = async () => ({
    ok: true,
    json: async () => ({
      build: "abc1234", business: "Bento Local", pending: 0, up: "1/3", missing: [], stt: true, tts: false,
      upstream: [
        { model: "primary", host: "http://localhost:1234", up: true },
        { model: "qwen3.8-9b-distill-uncensored-heretic", host: "http://192.168.0.245:1234", up: false }
      ]
    })
  });
  const h = harness();

  await h.fetchStatus();

  assert.equal(h.lines[1][0], "[status] primary@http://localhost:1234 (up), qwen3.8-9b-distill-uncensored-heretic@http://192.168.0.245:1234 (down) · stt on · tts off");
  assert.equal(h.lines[1][1], "out");
});

test("/status prints the top-layer fill when the self-notes file has entries", async () => {
  context.fetch = async () => ({
    ok: true,
    json: async () => ({
      build: "abc1234", business: "Bento Local", pending: 0, up: "3/3", missing: [], stt: true, tts: true,
      self_notes: { count: 2, bytes: 128 },
      upstream: [ { model: "primary", host: "http://localhost:1234", up: true } ]
    })
  });
  const h = harness();

  await h.fetchStatus();

  assert.equal(h.lines[1][0], "[status] primary@http://localhost:1234 (up) · stt on · tts on · crenças 2 (128 B)");
});

test("/status omits the fill marker when the self-notes file is empty", async () => {
  context.fetch = async () => ({
    ok: true,
    json: async () => ({
      build: "abc1234", business: "Bento Local", pending: 0, up: "3/3", missing: [], stt: true, tts: true,
      self_notes: null,
      upstream: [ { model: "primary", host: "http://localhost:1234", up: true } ]
    })
  });
  const h = harness();

  await h.fetchStatus();

  assert.equal(h.lines[1][0], "[status] primary@http://localhost:1234 (up) · stt on · tts on");
});

test("/status flags the missing hosts on their own error line", async () => {
  context.fetch = async () => ({
    ok: true,
    json: async () => ({
      build: "abc1234", business: "Bento Local", pending: 0, up: "1/2", stt: true, tts: true,
      missing: [ "qwen3.8-9b-distill-uncensored-heretic@http://192.168.0.245:1234" ],
      upstream: [
        { model: "primary", host: "http://localhost:1234", up: true },
        { model: "qwen3.8-9b-distill-uncensored-heretic", host: "http://192.168.0.245:1234", up: false }
      ]
    })
  });
  const h = harness();

  await h.fetchStatus();

  assert.deepEqual(h.lines[h.lines.length - 1],
    [ "[status] fora: qwen3.8-9b-distill-uncensored-heretic@http://192.168.0.245:1234", "err" ]);
});

test("/status reports an HTTP failure instead of printing a made-up status", async () => {
  context.fetch = async () => ({ ok: false, status: 503, json: async () => null });
  const h = harness();

  await h.fetchStatus();

  assert.deepEqual(h.lines[h.lines.length - 1], ["[status] HTTP 503", "err"]);
});

test("/status degrades to a connection error when the server cannot be reached", async () => {
  context.fetch = async () => { throw new Error("down"); };
  const h = harness();

  await h.fetchStatus();

  assert.deepEqual(h.lines[h.lines.length - 1], ["[status] sem conexão", "err"]);
});

test("runCommand dispatches /status to fetchStatus", async () => {
  const calls = [];
  const h = harness();
  h.fetchStatus = () => calls.push("/status");

  h.runCommand("/status");

  assert.deepEqual(calls, [ "/status" ]);
});