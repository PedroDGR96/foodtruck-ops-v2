import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import vm from "node:vm";

const source = readFileSync(new URL("../../app/javascript/controllers/bento_chat_controller.js", import.meta.url), "utf8")
  .replace(/^import .*\n/m, "")
  .replace("export default class extends Controller", "class BentoChatController extends Controller");

// Real timers are required so the request-timeout AbortController actually
// fires; a hung upstream must release the line rather than trap it forever.
const context = vm.createContext({
  Controller: class {},
  AbortController,
  Blob: class { constructor(parts, type) { this.parts = parts; this.type = type; } },
  File: class { constructor(parts, name, options) { this.parts = parts; this.name = name; this.type = options.type; } },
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
    localStorage: {
      getItem(key) { return this.values[key] ?? null; },
      setItem(key, value) { this.values[key] = value; },
      values: {}
    }
  }
});
vm.runInContext(`${source}\nthis.BentoChatController = BentoChatController`, context);
const Controller = context.BentoChatController;

function target(extra = {}) {
  return { classList: { toggle() {}, add() {}, remove() {} }, setAttribute() {}, addEventListener() {}, removeEventListener() {}, focus() {}, ...extra };
}

function harness(overrides = {}) {
  const h = Object.create(Controller.prototype);
  Object.assign(h, {
    covert: false,
    attempts: 0,
    inputTarget: target({ value: "", disabled: false }),
    chatAbortController: null,
    uploadingImage: false,
    pendingImage: null,
    attachTarget: target(),
    mode: "smart",
    audioCtx: null,
    callActive: false,
    room: null,
    soundEnabled: false,
    soundMuted: false,
    soundGeneration: 0,
    recordingGeneration: 0,
    recordingPending: false,
    recorder: null,
    houseListeningActive: false,
    stt: true,
    audioEnabled: true,
    stopSpeaking() {},
    clearAutoLook() {},
    stopEyes() {},
    clearPendingImage() { this.pendingImage = null; },
    reconcile() {},
    scheduleReconcile(delay) { h.reconcileScheduled.push(delay); },
    showPending(text) { h.pendingText = text; },
    dropPending() {},
    scrollBottom() {},
    appendLine() {},
    applyHistoryVisibility() {},
    consoleLine(text, cls = "") { h.lines.push([text, cls]); },
    completionsBody: Controller.prototype.completionsBody,
    reconcileScheduled: [],
    lines: [],
    pendingText: ""
  }, overrides);
  return h;
}

test("typed non-command message submits and the line unlocks after the reply", async () => {
  const fetches = [];
  context.fetch = (url, opts) => {
    fetches.push([url, opts]);
    return Promise.resolve({ ok: true, json: async () => ({}) });
  };
  const h = harness({ inputTarget: target({ value: "olá bento", disabled: false }) });
  h.send({ preventDefault() {} });
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(fetches.length, 1);
  assert.equal(fetches[0][0], "/v1/chat/completions");
  assert.equal(JSON.parse(fetches[0][1].body).messages[0].content, "olá bento");
  assert.equal(h.inputTarget.disabled, false);
  assert.equal(h.inputTarget.value, "");
});

test("a hung completions fetch times out, reports a status, and releases the line", async () => {
  context.fetch = (url, opts) => new Promise((resolve, reject) => {
    opts.signal.addEventListener("abort", () => reject(new Error("AbortError")));
  });
  const h = harness({ requestTimeoutMs: 5, inputTarget: target({ value: "oi", disabled: false }) });
  h.send({ preventDefault() {} });
  assert.equal(h.inputTarget.disabled, true);
  await new Promise((resolve) => setTimeout(resolve, 60));
  assert.equal(h.inputTarget.disabled, false);
  assert.match(h.pendingText, /demorou demais/);
  assert.ok(h.reconcileScheduled.includes(400));

  let sent = 0;
  context.fetch = async () => { sent += 1; return { ok: true, json: async () => ({}) }; };
  h.inputTarget.value = "de novo";
  h.send({ preventDefault() {} });
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(sent, 1);
});

test("a stale input lock with no request in flight is released on send", async () => {
  let posted = null;
  context.fetch = async (url, opts) => { posted = opts; return { ok: true, json: async () => ({}) }; };
  const h = harness({ chatAbortController: null, uploadingImage: false, inputTarget: target({ value: "oi", disabled: true }) });
  h.send({ preventDefault() {} });
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(h.inputTarget.disabled, false);
  assert.ok(posted);
  assert.ok(h.lines.some(([text]) => /destravada/.test(text)));
});

test("an in-flight request is reported instead of silently dropping the submit", async () => {
  let called = 0;
  context.fetch = async () => { called += 1; return { ok: true, json: async () => ({}) }; };
  const active = new AbortController();
  const h = harness({
    chatAbortController: active,
    inputTarget: target({ value: "oi", disabled: true })
  });
  h.send({ preventDefault() {} });
  assert.equal(called, 0);
  assert.equal(h.inputTarget.value, "oi");
  assert.ok(h.lines.some(([text, cls]) => cls === "dim" && /linha ocupada/.test(text)));
});

test("a preprocessing throw surfaces a failure instead of silently dropping the submit", async () => {
  let called = 0;
  context.fetch = async () => { called += 1; return { ok: true, json: async () => ({}) }; };
  const h = harness({ inputTarget: target({ value: "oi", disabled: false }) });
  h.stopSpeaking = () => { throw new Error("boom"); };
  h.send({ preventDefault() {} });
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(called, 0);
  assert.ok(h.lines.some(([text, cls]) => cls === "err" && /falha ao enviar/.test(text)));
  assert.equal(h.inputTarget.value, "oi");
  assert.equal(h.inputTarget.disabled, false);
});

test("a hanging media permission prompt times out and clears the pending flag", async () => {
  context.navigator.mediaDevices.getUserMedia = () => new Promise(() => {});
  const h = harness({ requestTimeoutMs: 5, cancelRecording() { this.recordingPending = false; }, transcribeRecording() {}, setCallPhase() {} });
  const pending = h.toggleRecording();
  await new Promise((resolve) => setTimeout(resolve, 60));
  await pending;
  assert.equal(h.recordingPending, false);
});

test("the visible Send button is disabled while a request is in flight and released on settle", async () => {
  context.fetch = (url, opts) => new Promise((resolve, reject) => {
    opts.signal.addEventListener("abort", () => reject(new Error("AbortError")));
  });
  const button = target();
  const h = harness({ requestTimeoutMs: 5, sendButtonElement: button, inputTarget: target({ value: "oi", disabled: false }) });
  h.send({ preventDefault() {} });
  assert.equal(button.disabled, true);
  await new Promise((resolve) => setTimeout(resolve, 60));
  assert.equal(button.disabled, false);
  assert.equal(h.inputTarget.disabled, false);
});

test("the Send button mirrors the stale-lock heal on a disabled line", async () => {
  let posted = null;
  context.fetch = async (url, opts) => { posted = opts; return { ok: true, json: async () => ({}) }; };
  const button = target({ disabled: true });
  const h = harness({ chatAbortController: null, uploadingImage: false, sendButtonElement: button, inputTarget: target({ value: "oi", disabled: true }) });
  h.send({ preventDefault() {} });
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(button.disabled, false);
  assert.equal(h.inputTarget.disabled, false);
  assert.ok(posted);
});