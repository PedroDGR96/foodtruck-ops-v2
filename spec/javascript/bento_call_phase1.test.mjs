import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import vm from "node:vm";

const source = readFileSync(new URL("../../app/javascript/controllers/bento_chat_controller.js", import.meta.url), "utf8")
  .replace(/^import .*\n/m, "")
  .replace("export default class extends Controller", "class BentoChatController extends Controller");
const context = vm.createContext({ Controller: class {}, Blob: class {}, File: class {}, console, document: {}, navigator: {}, setTimeout, clearTimeout, setInterval, clearInterval, window: { localStorage: { getItem() { return null; }, setItem() {} } } });
vm.runInContext(`${source}\nthis.BentoChatController = BentoChatController`, context);
const Controller = context.BentoChatController;

function element(extra = {}) {
  return { classList: { toggle() {} }, setAttribute() {}, hidden: true, textContent: "", ...extra };
}

function harness(overrides = {}) {
  const h = Object.create(Controller.prototype);
  Object.assign(h, {
    callActive: false,
    callMuted: false,
    callPhase: "ready",
    callButtonTarget: element(),
    callPanelTarget: element(),
    callStateTarget: element(),
    callRecordingTarget: element(),
    callListeningTarget: element(),
    callSpeakingTarget: element(),
    callMuteTarget: element(),
    callStopTarget: element(),
    cameraStream: null,
    recorder: null,
    recordingGeneration: 0,
    recordingPending: false,
    recordingChunks: [],
    autoLookEnabled: false,
    autoLookTimer: null,
    autoLookCountdownTimer: null,
    lookCountdownTarget: element(),
    autoLookTarget: element({ checked: false }),
    soundEnabled: false,
    soundMuted: false,
    soundGeneration: 0,
    audioCtx: null,
    bufferSource: null,
    setCallState: Controller.prototype.setCallState,
    setCallPhase: Controller.prototype.setCallPhase,
    stopCamera() {},
    cancelRecording() { h.cancelled = true; },
    stopSpeaking() { h.stoppedSound = true; },
    clearAutoLook() {},
    speak: async () => {},
    consoleLine() {}
  }, overrides);
  return h;
}

test("Call starts as an explicit idle turn and never opens media", () => {
  const h = harness();
  let mediaRequested = false;
  context.navigator.mediaDevices = { getUserMedia: () => { mediaRequested = true; } };
  h.toggleCall();
  assert.equal(h.callActive, true);
  assert.equal(h.callPanelTarget.hidden, false);
  h.stopCall();
  assert.equal(h.callActive, false);
  assert.equal(h.cancelled, true);
  assert.equal(mediaRequested, false);
});

test("Call phases expose recording, listening, and speaking indicators", () => {
  const h = harness();
  h.toggleCall();
  h.setCallPhase("recording");
  assert.equal(h.callRecordingTarget.hidden, false);
  h.setCallPhase("listening");
  assert.equal(h.callListeningTarget.hidden, false);
  h.setCallPhase("speaking");
  assert.equal(h.callSpeakingTarget.hidden, false);
});

test("Call mute and stop cancel recording and playback", () => {
  const h = harness();
  h.toggleCall();
  h.toggleCallMute();
  assert.equal(h.callMuted, true);
  assert.equal(h.cancelled, true);
  assert.equal(h.stoppedSound, true);
  h.stopCall();
  assert.equal(h.callActive, false);
});
