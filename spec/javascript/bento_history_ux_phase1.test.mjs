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
  document: { querySelector: () => ({ content: "" }), visibilityState: "visible" },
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

function line(id, role) {
  return { dataset: { bentoId: id, bentoRole: role }, classList: { contains: () => false }, hidden: false, remove() {} };
}

function deferred() {
  let resolve;
  const promise = new Promise((done) => { resolve = done; });
  return { promise, resolve };
}

function harness(rows = []) {
  const h = Object.create(Controller.prototype);
  const lines = rows.map((row) => line(row.id, row.role));
  h.logTarget = {
    querySelectorAll(selector) {
      if (selector === ".ln[data-bento-id]") return lines;
      if (selector === ".ln" || selector === ".pending") return selector === ".ln" ? lines : [];
      return [];
    }
  };
  Object.assign(h, {
    stealthMode: false,
    stealthToggleTarget: { classList: { toggle() {} }, setAttribute() {}, textContent: "" },
    rendered: new Set(rows.map((row) => row.id)),
    lastResponseText: "old",
    attempts: 2,
    historyGeneration: 0,
    historyReloadPending: false,
    historyReloadAbortController: null,
    reconcileAbortController: null,
    reconciling: false,
    synced: false,
    covert: false,
    renderRow(row) {
      lines.push(line(row.id, row.role));
      h.rendered.add(row.id);
      if (row.role === "assistant") h.lastResponseText = row.content;
    },
    setStealthState: Controller.prototype.setStealthState,
    applyHistoryVisibility: Controller.prototype.applyHistoryVisibility,
    clearVisibleHistory: Controller.prototype.clearVisibleHistory,
    reloadLatestHistory: Controller.prototype.reloadLatestHistory,
    mergeLatestHistory: Controller.prototype.mergeLatestHistory,
    reconcile: Controller.prototype.reconcile,
    panicStop: Controller.prototype.panicStop,
    invalidateHistoryRequests: Controller.prototype.invalidateHistoryRequests,
    stopHouseListening() {},
    setAudioEnabledState() {},
    setCallState() {},
    setCallPhase() {},
    cancelRecording() {},
    stopSpeaking() {},
    showSyncProgress() {},
    hideSyncProgress() {},
    scheduleReconcile() {}
  });
  h.lines = lines;
  return h;
}

test("clear visible history requires confirmation and preserves the rendered-id registry", () => {
  const h = harness([{ id: "old", role: "assistant", content: "old" }]);
  context.window.confirm = () => false;
  assert.equal(h.clearVisibleHistory(), false);
  assert.equal(h.lines.length, 1);
  context.window.confirm = () => true;
  assert.equal(h.clearVisibleHistory(), true);
  h.lines.length = 0;
  assert.equal(h.lines.length, 0);
  assert.equal(h.lastResponseText, "");
  assert.equal(h.rendered.has("old"), true);
});

test("deferred Clear invalidates a reload and prevents a late detached merge", async () => {
  const h = harness([{ id: "old", role: "assistant", content: "old" }]);
  const pending = deferred();
  context.fetch = async () => pending.promise;
  const reload = h.reloadLatestHistory();
  h.clearVisibleHistory();
  pending.resolve({ ok: true, json: async () => [{ id: "late", role: "assistant", content: "late" }] });
  assert.equal(await reload, false);
  assert.equal(h.lines.some((item) => item.dataset.bentoId === "late"), false);
});

test("deferred reconcile is ignored after history invalidation", async () => {
  const h = harness([{ id: "old", role: "assistant", content: "old" }]);
  const pending = deferred();
  context.fetch = async () => pending.promise;
  const reconcile = h.reconcile();
  h.invalidateHistoryRequests();
  pending.resolve({ ok: true, json: async () => [{ id: "late", role: "assistant", content: "late" }] });
  assert.equal(await reconcile, false);
  assert.equal(h.lines.some((item) => item.dataset.bentoId === "late"), false);
});

test("page lifecycle panic aborts a pending latest reload before it can merge", async () => {
  const h = harness([{ id: "old", role: "assistant", content: "old" }]);
  const pending = deferred();
  context.fetch = async () => pending.promise;
  const reload = h.reloadLatestHistory();
  h.panicStop();
  pending.resolve({ ok: true, json: async () => [{ id: "late", role: "assistant", content: "late" }] });
  assert.equal(await reload, false);
  assert.equal(h.lines.some((item) => item.dataset.bentoId === "late"), false);
});

test("latest reload appends only messages newer than the current visible boundary", async () => {
  const h = harness([{ id: "old", role: "assistant", content: "old" }]);
  context.fetch = async () => ({ ok: true, json: async () => [
    { id: "old", role: "assistant", content: "old" },
    { id: "latest", role: "assistant", content: "latest" }
  ] });
  assert.equal(await h.reloadLatestHistory(), true);
  assert.deepEqual(h.lines.map((item) => item.dataset.bentoId), [ "old", "latest" ]);
  assert.equal(h.rendered.has("latest"), true);
});

test("latest reload keeps the progress bar alive when a prompt is mid-generation", async () => {
  const h = harness([{ id: "old", role: "assistant", content: "old" }]);
  const progress = { shown: [], hidden: 0, poll: null };
  h.showSyncProgress = (label, start) => progress.shown.push([label, start]);
  h.hideSyncProgress = () => { progress.hidden += 1 };
  h.scheduleReconcile = (delay) => { progress.poll = delay; };
  context.fetch = async () => ({ ok: true, json: async () => [
    { id: "u1", role: "user", content: "oi", generation_status: "running",
      created_at: "2026-09-26T00:00:00Z" }
  ] });
  assert.equal(await h.reloadLatestHistory(), true);
  assert.equal(progress.shown.length, 1);
  assert.match(progress.shown[0][0], /gerando/);
  assert.equal(progress.shown[0][1], Date.parse("2026-09-26T00:00:00Z"));
  assert.equal(progress.poll, 8000);
});

test("latest reload hides the progress bar when nothing is in flight", async () => {
  const h = harness([{ id: "old", role: "assistant", content: "old" }]);
  const progress = { shown: 0, hidden: 0 };
  h.showSyncProgress = () => { progress.shown += 1; };
  h.hideSyncProgress = () => { progress.hidden += 1; };
  context.fetch = async () => ({ ok: true, json: async () => [
    { id: "old", role: "assistant", content: "old" },
    { id: "a1", role: "assistant", content: "pronta" }
  ] });
  assert.equal(await h.reloadLatestHistory(), true);
  assert.equal(progress.shown, 0);
  assert.equal(progress.hidden, 1);
});

test("Stealth hides older messages and toggling off restores the current UI", () => {
  const h = harness([
    { id: "one", role: "user", content: "one" },
    { id: "two", role: "assistant", content: "two" },
    { id: "three", role: "user", content: "three" }
  ]);
  h.toggleStealthMode = Controller.prototype.toggleStealthMode;
  h.toggleStealthMode();
  assert.equal(h.stealthMode, true);
  assert.equal(storage.get("bento-stealth-mode"), "1");
  assert.equal(h.lines.find((item) => item.dataset.bentoId === "one").hidden, true);
  assert.equal(h.lines.find((item) => item.dataset.bentoId === "two").hidden, false);
  assert.equal(h.lines.find((item) => item.dataset.bentoId === "three").hidden, true);
  h.toggleStealthMode();
  assert.equal(h.stealthMode, false);
  assert.equal(h.lines.every((item) => item.hidden === false), true);
  assert.equal(storage.get("bento-stealth-mode"), "0");
});
