import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import vm from "node:vm";

const source = readFileSync(new URL("../../app/javascript/controllers/bento_chat_controller.js", import.meta.url), "utf8")
  .replace(/^import .*\n/m, "")
  .replace("export default class extends Controller", "class BentoChatController extends Controller");
const context = vm.createContext({
  Controller: class {},
  Blob: class {},
  File: class {},
  console,
  clearInterval,
  clearTimeout,
  document: { getElementById: () => null },
  navigator: { userAgent: "", userAgentData: undefined, maxTouchPoints: 0 },
  setInterval,
  setTimeout,
  window: { AbortController }
});
vm.runInContext(`${source}\nthis.BentoChatController = BentoChatController`, context);
const Controller = context.BentoChatController;

function element(extra = {}) {
  return {
    classList: { toggle() {} },
    addEventListener() {},
    removeEventListener() {},
    setAttribute() {},
    querySelectorAll: () => [],
    ...extra
  };
}

function harness(overrides = {}) {
  const h = Object.create(Controller.prototype);
  const stream = { getTracks: () => [{ stop() {} }] };
  Object.assign(h, {
    audioEnabled: true,
    autoLookEnabled: false,
    autoLookSeconds: 60,
    autoLookTimer: null,
    autoLookCountdownTimer: null,
    cameraGeneration: 0,
    cameraPending: false,
    cameraStream: null,
    callIndicatorTarget: element({ hidden: true }),
    lookCountdownTarget: element({ hidden: true, textContent: "" }),
    cameraTarget: element(),
    cameraPanelTarget: element({ hidden: true }),
    cameraSnapshotTarget: element({ hidden: true }),
    cameraPreviewTarget: element({ play: async () => {}, videoWidth: 640, videoHeight: 480 }),
    autoLookTarget: element({ checked: false }),
    autoLookIntervalTarget: element({ value: "60" }),
    inputTarget: element({ value: "", disabled: false, focus() {} }),
    logTarget: element(),
    covert: false,
    stt: true,
    formTarget: element({ dataset: {} }),
    modeTarget: element(),
    setAudioState() {},
    setAudioEnabledState() {},
    consoleLine() {},
    stopCamera: Controller.prototype.stopCamera,
    cancelRecording: Controller.prototype.cancelRecording,
    stream
  }, overrides);
  return h;
}

test("camera consent activation requests video-only and activates the preview", async () => {
  let options;
  context.navigator.mediaDevices = { getUserMedia: async (value) => { options = value; return { getTracks: () => [{ stop() {} }] }; } };
  const h = harness();
  await h.toggleCamera();
  assert.equal(options.video.facingMode, "user");
  assert.equal(options.audio, false);
  assert.equal(h.cameraStream !== null, true);
});

test("camera permission denial clears state and reports a safe error", async () => {
  context.navigator.mediaDevices = { getUserMedia: async () => { const error = new Error("denied"); error.name = "NotAllowedError"; throw error; } };
  const messages = [];
  const h = harness({ consoleLine: (message) => messages.push(message) });
  await h.toggleCamera();
  assert.equal(h.cameraStream, null);
  assert.match(messages[0], /permissão negada/);
});

test("Auto-look rejects bounds, drives a countdown, and schedules snapshots", () => {
  let timeoutCallback;
  let intervalCallback;
  context.setTimeout = (callback, delay) => { timeoutCallback = { callback, delay }; return 1; };
  context.clearTimeout = () => {};
  context.setInterval = (callback) => { intervalCallback = callback; return 1; };
  context.clearInterval = () => {};
  const h = harness({ cameraStream: { getTracks: () => [] }, captureSnapshot() { h.shots = (h.shots || 0) + 1; } });
  h.autoLookTarget.checked = true;
  h.autoLookIntervalTarget.value = "29";
  h.toggleAutoLook();
  assert.equal(h.autoLookTarget.checked, false);
  h.autoLookTarget.checked = true;
  h.autoLookIntervalTarget.value = "3601";
  h.toggleAutoLook();
  assert.equal(h.autoLookTarget.checked, false);
  h.autoLookTarget.checked = true;
  h.autoLookIntervalTarget.value = "30";
  h.toggleAutoLook();
  assert.equal(timeoutCallback.delay, 30000);
  intervalCallback();
  assert.equal(h.lookCountdownTarget.textContent, "próximo look: 29s");
  timeoutCallback.callback();
  assert.equal(h.shots, 1);
  h.clearAutoLook();
  assert.equal(h.lookCountdownTarget.hidden, true);
});

test("normal chat submission and lifecycle cleanup cancel Auto-look", () => {
  let cancelled = false;
  const h = harness({ clearAutoLook() { cancelled = true; }, postMessage() {} });
  h.inputTarget.value = "hello";
  h.send({ preventDefault() {} });
  assert.equal(cancelled, true);

  const tracks = [{ stop() { this.stopped = true; } }];
  h.autoLookTarget.checked = true;
  h.cameraStream = { getTracks: () => tracks };
  h.stopCamera();
  assert.equal(tracks[0].stopped, true);
  assert.equal(h.autoLookTarget.checked, false);
  assert.equal(h.lookCountdownTarget.hidden, true);
});

test("pagehide and hidden-page listeners invoke camera cleanup", () => {
  const windowListeners = {};
  const documentListeners = {};
  context.window = { AbortController, addEventListener: (name, callback) => { windowListeners[name] = callback; }, removeEventListener() {} };
  context.document = { visibilityState: "visible", addEventListener: (name, callback) => { documentListeners[name] = callback; }, removeEventListener() {}, querySelectorAll: () => [], getElementById: () => null };
  const tracks = [{ stop() { this.stopped = true; } }];
  const h = harness({
    cameraStream: { getTracks: () => tracks },
    setAudioEnabledState() {},
    loadMode: () => "smart",
    scrollBottom() {},
    stopRecording() {}
  });
  h.connect();
  h.cameraStream = { getTracks: () => tracks };
  windowListeners.pagehide();
  assert.equal(tracks[0].stopped, true);
  h.cameraStream = { getTracks: () => tracks };
  context.document.visibilityState = "hidden";
  documentListeners.visibilitychange();
  assert.equal(tracks[0].stopped, true);
  h.disconnect();
});
