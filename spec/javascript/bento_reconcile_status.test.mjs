import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import vm from "node:vm";

const source = readFileSync(new URL("../../app/javascript/controllers/bento_chat_controller.js", import.meta.url), "utf8")
  .replace(/^import .*\n/m, "")
  .replace("export default class extends Controller", "class BentoChatController extends Controller");
const storage = new Map();
const context = vm.createContext({
  Controller: class {},
  console,
  clearTimeout,
  setTimeout,
  setInterval: () => 0,
  clearInterval: () => {},
  document: { querySelector: () => null, visibilityState: "visible" },
  fetch: async () => ({ ok: true, json: async () => [] }),
  window: {
    AbortController,
    localStorage: {
      getItem(key) { return storage.get(key) ?? null; },
      setItem(key, value) { storage.set(key, String(value)); }
    },
    location: { origin: "http://localhost" },
    confirm: () => true,
    requestAnimationFrame: () => 1,
    cancelAnimationFrame() {}
  }
});
vm.runInContext(`${source}\nthis.BentoChatController = BentoChatController`, context);
const Controller = context.BentoChatController;

function deferred() {
  let resolve;
  const promise = new Promise((done) => { resolve = done; });
  return { promise, resolve };
}

// Harness for the reconcile() repair loop: exercises the orphan-user branch
// (generation_status bookkeeping from the server) without a DOM.
function harness(rows) {
  const h = Object.create(Controller.prototype);
  const calls = { schedule: [], appendLine: [], pending: [] };
  const renderedIds = new Set(rows.filter((row) => row.role === "assistant").map((row) => row.id));
  Object.assign(h, {
    stealthMode: false,
    stealthToggleTarget: { classList: { toggle() {} }, setAttribute() {}, textContent: "" },
    progressBarTarget: { hidden: true, classList: { toggle() {} } },
    progressTextTarget: { textContent: "" },
    syncStartedAt: null,
    syncElapsedTimer: null,
    rendered: renderedIds,
    lastResponseText: "",
    attempts: 0,
    reconcilePollMax: 225,
    historyGeneration: 0,
    historyReloadPending: false,
    historyReloadAbortController: null,
    reconcileAbortController: null,
    reconciling: false,
    synced: false,
    covert: false,
    logTarget: {
      querySelector() { return null; },
      querySelectorAll() { return []; }
    },
    renderRow() {},
    applyHistoryVisibility() {},
    scrollBottom() {},
    speak() {},
    stopSpeaking() {},
    dropPending() { calls.pending.push("drop"); },
    appendLine(cls, prompt, text) { calls.appendLine.push([cls, text]); },
    showPending(text) { calls.pending.push(text); },
    scheduleReconcile(delay) { calls.schedule.push(delay); },
    invalidateHistoryRequests: Controller.prototype.invalidateHistoryRequests
  });
  h.calls = calls;
  return h;
}

test("reconcile keeps repairing while a prompt row is still in flight (queued)", async () => {
  const h = harness([]);
  h.fetch = async () => ({ ok: true, json: async () => [
    { id: "u1", role: "user", content: "oi bento", generation_status: "queued" }
  ] });
  context.fetch = h.fetch;

  assert.equal(await h.reconcile(), true);
  assert.equal(h.attempts, 1);
  assert.deepEqual(h.calls.schedule, [8000]);
  assert.equal(h.calls.pending[0], "[worker] aguardando upstream…");
});

test("reconcile shows the pending 'aguardando' state on the first pass", async () => {
  const h = harness([]);
  h.fetch = async () => ({ ok: true, json: async () => [
    { id: "u1", role: "user", content: "oi bento", generation_status: "running" }
  ] });
  context.fetch = h.fetch;

  assert.equal(await h.reconcile(), true);
  assert.equal(h.attempts, 1);
  assert.equal(h.calls.pending[0], "[worker] aguardando upstream…");
});

test("the sync progress bar labels the queued stage and shows elapsed time", async () => {
  const h = harness([]);
  h.fetch = async () => ({ ok: true, json: async () => [
    { id: "u1", role: "user", content: "oi bento", generation_status: "queued" }
  ] });
  context.fetch = h.fetch;

  assert.equal(await h.reconcile(), true);
  assert.equal(h.progressBarTarget.hidden, false);
  assert.match(h.progressTextTarget.textContent, /na fila/);
  assert.match(h.progressTextTarget.textContent, /\d+s/);
});

test("the sync progress bar switches to 'gerando' while the worker generates", async () => {
  const h = harness([]);
  h.fetch = async () => ({ ok: true, json: async () => [
    { id: "u1", role: "user", content: "oi bento", generation_status: "running" }
  ] });
  context.fetch = h.fetch;

  assert.equal(await h.reconcile(), true);
  assert.equal(h.progressBarTarget.hidden, false);
  assert.match(h.progressTextTarget.textContent, /gerando resposta/);
});

test("syncNow immediately re-polls and clears the stale safety cap", async () => {
  const h = harness([]);
  h.attempts = 500;
  h.fetch = async () => ({ ok: true, json: async () => [] });
  context.fetch = h.fetch;

  assert.equal(h.syncNow(), true);
  assert.equal(h.attempts, 0);
});

test("reconcile waits far past the old 6-poll cap while the job runs", async () => {
  const h = harness([]);
  h.attempts = 220;
  h.fetch = async () => ({ ok: true, json: async () => [
    { id: "u1", role: "user", content: "oi bento", generation_status: "running" }
  ] });
  context.fetch = h.fetch;

  assert.equal(await h.reconcile(), true);
  assert.equal(h.attempts, 221);
  assert.deepEqual(h.calls.schedule, [8000]);
});

test("reconcile renders the real failure and stops polling when the job failed", async () => {
  const h = harness([]);
  h.fetch = async () => ({ ok: true, json: async () => [
    { id: "u1", role: "user", content: "oi bento", generation_status: "failed",
      generation_error: "mi50: at concurrency limit" }
  ] });
  context.fetch = h.fetch;

  assert.equal(await h.reconcile(), true);
  assert.equal(h.attempts, 0);
  assert.deepEqual(h.calls.schedule, []);
  assert.deepEqual(h.calls.appendLine, [["err", "resposta interrompida: mi50: at concurrency limit"]]);
  assert.equal(h.progressBarTarget.hidden, true);
});

test("reconcile gives up on a durable stale state only after the safety cap", async () => {
  const h = harness([]);
  h.attempts = 224;
  h.fetch = async () => ({ ok: true, json: async () => [
    { id: "u1", role: "user", content: "oi bento", generation_status: "running" }
  ] });
  context.fetch = h.fetch;

  assert.equal(await h.reconcile(), true);
  assert.equal(h.attempts, 999);
  assert.deepEqual(h.calls.schedule, []);
  assert.deepEqual(h.calls.appendLine, [["dim", "o processamento demorou — recarregue a página para continuar"]]);
});

test("reconcile resolves the pending state once an assistant row answers the prompt", async () => {
  const h = harness([]);
  let round = 0;
  h.fetch = async () => {
    round += 1;
    const rows = round === 1
      ? [{ id: "u1", role: "user", content: "oi bento", generation_status: "running" }]
      : [
        { id: "u1", role: "user", content: "oi bento", generation_status: "succeeded" },
        { id: "a1", role: "assistant", content: "resposta" }
      ];
    return { ok: true, json: async () => rows };
  };
  context.fetch = h.fetch;

  assert.equal(await h.reconcile(), true);
  assert.equal(h.calls.pending[0], "[worker] aguardando upstream…");
  assert.equal(h.attempts, 1);

  assert.equal(await h.reconcile(), true);
  assert.equal(h.calls.pending.at(-1), "drop");
  assert.equal(h.attempts, 0);
  assert.deepEqual(h.calls.schedule, [8000]);
  assert.equal(h.progressBarTarget.hidden, true);
});

test("deferred reconcile is still ignored after history invalidation", async () => {
  const h = harness([]);
  const pending = deferred();
  h.fetch = async () => pending.promise;
  context.fetch = h.fetch;

  const reconcile = h.reconcile();
  h.invalidateHistoryRequests();
  pending.resolve({ ok: true, json: async () => [{ id: "late", role: "assistant", content: "late" }] });
  assert.equal(await reconcile, false);
});