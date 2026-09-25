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

test("/memoria with a mode posts it to the endpoint and reports the result", async () => {
  const fetches = [];
  context.fetch = (url, opts) => {
    fetches.push([url, opts]);
    return Promise.resolve({ ok: true, json: async () => ({ mode: "hybrid" }) });
  };
  const h = harness();

  await h.setMemoryMode("hybrid");

  assert.equal(fetches.length, 1);
  assert.equal(fetches[0][0], "/v1/chat/memory-mode");
  assert.equal(fetches[0][1].method, "POST");
  assert.equal(JSON.parse(fetches[0][1].body).mode, "hybrid");
  assert.deepEqual(h.lines[h.lines.length - 1], ["[memoria] modo atual: hybrid", "out"]);
});

test("/memoria without arguments queries the current mode", async () => {
  const fetches = [];
  context.fetch = (url, opts) => {
    fetches.push([url, opts]);
    return Promise.resolve({ ok: true, json: async () => ({ mode: "living" }) });
  };
  const h = harness();

  await h.setMemoryMode(undefined);

  assert.equal(fetches.length, 1);
  assert.equal(fetches[0][1].method, "GET");
  assert.equal(fetches[0][1].body, undefined);
  assert.deepEqual(h.lines[h.lines.length - 1], ["[memoria] modo atual: living", "out"]);
});

test("/memoria surfaces an upstream rejection to the console and stays silent on nothing", async () => {
  context.fetch = async () => {
    throw new Error("network down");
  };
  const h = harness();

  await h.setMemoryMode("hybrid");
  assert.deepEqual(h.lines[h.lines.length - 1], ["[memoria] sem conexão", "err"]);
});

test("runCommand dispatches /memoria to setMemoryMode with the first argument", async () => {
  const calls = [];
  const h = harness();
  h.setMemoryMode = (mode) => { calls.push(mode); return Promise.resolve(); };

  h.runCommand("/memoria living");
  h.runCommand("/memoria");

  assert.deepEqual(calls, ["living", undefined]);
});