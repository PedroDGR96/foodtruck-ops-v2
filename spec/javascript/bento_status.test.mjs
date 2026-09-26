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

test("/status prints build, business and pending count from the endpoint", async () => {
  context.fetch = async () => ({
    ok: true,
    json: async () => ({ build: "abc1234", business: "Bento Local", pending: 2, upstream: [] })
  });
  const h = harness();

  await h.fetchStatus();

  assert.match(h.lines[0][0], /build abc1234 · Bento Local · 2 na fila/);
  assert.equal(h.lines[0][1], "out");
});

test("/status prints the comma-joined upstream spare chain", async () => {
  context.fetch = async () => ({
    ok: true,
    json: async () => ({
      build: "abc1234", business: "Bento Local", pending: 0,
      upstream: [ "qwen3.8-9b-distill-uncensored-heretic", "qwen3.8-9b-heretic-uncensored-nvfp4" ]
    })
  });
  const h = harness();

  await h.fetchStatus();

  assert.equal(h.lines[1][0], "[status] upstream qwen3.8-9b-distill-uncensored-heretic, qwen3.8-9b-heretic-uncensored-nvfp4");
  assert.equal(h.lines[1][1], "out");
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