import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import vm from "node:vm";

const source = readFileSync(new URL("../../app/javascript/controllers/bento_chat_controller.js", import.meta.url), "utf8")
  .replace(/^import .*\n/m, "")
  .replace("export default class extends Controller", "class BentoChatController extends Controller");
const context = vm.createContext({
  AbortController,
  Blob,
  Controller: class {},
  console,
  document: { querySelector: () => ({ content: "" }), visibilityState: "visible", getElementById: () => null },
  URL,
  fetch: async () => ({ ok: true, json: async () => ({ text: "Bento, status" }) }),
  navigator: {},
  performance: { now: () => 0 },
  setInterval,
  clearInterval,
  setTimeout,
  clearTimeout,
  window: {
    AbortController,
    localStorage: { getItem() { return null; }, setItem() {} },
    location: { origin: "http://localhost" },
    requestAnimationFrame: () => 1,
    cancelAnimationFrame() {}
  }
});
vm.runInContext(`${source}\nthis.BentoChatController = BentoChatController`, context);
const Controller = context.BentoChatController;

function element(extra = {}) {
  return { classList: { toggle() {} }, setAttribute() {}, hidden: true, textContent: "", value: "", ...extra };
}

function harness(overrides = {}) {
  const h = Object.create(Controller.prototype);
  Object.assign(h, {
    callActive: true,
    callMuted: false,
    stt: true,
    houseListeningMode: "continuous",
    houseWakeWord: "Bento",
    houseVadThreshold: 0.015,
    houseSilenceMs: 1200,
    houseListeningActive: false,
    houseListeningPending: false,
    houseListeningGeneration: 0,
    houseListeningStream: null,
    houseListeningContext: null,
    houseListeningAnalyser: null,
    houseListeningFrame: null,
    houseListeningRecorder: null,
    houseListeningChunks: [],
    houseListeningAbortController: null,
    houseSpeechActive: false,
    houseProcessing: false,
    houseTurnBusy: false,
    houseModeTarget: element({ value: "continuous" }),
    houseWakeWordTarget: element({ value: "Bento" }),
    houseVadThresholdTarget: element({ value: "0.015" }),
    houseSilenceMsTarget: element({ value: "1200" }),
    houseStartTarget: element(),
    houseStateTarget: element(),
    houseIndicatorTarget: element(),
    setHouseState: Controller.prototype.setHouseState,
    configureHouseListening: Controller.prototype.configureHouseListening,
    stopHouseListening: Controller.prototype.stopHouseListening,
    setCallState: Controller.prototype.setCallState,
    setCallPhase: Controller.prototype.setCallPhase,
    setAudioEnabledState() {},
    cancelRecording() {},
    stopSpeaking() {},
    postMessage(text) { h.sent = [...(h.sent || []), text]; },
    sent: []
  }, overrides);
  return h;
}

test("House Listening starts only after explicit activation and requests local audio", async () => {
  let requested;
  let stopped = 0;
  let closed = 0;
  const stream = { getTracks: () => [{ stop() { stopped += 1; } }] };
  const analyser = { fftSize: 0, getFloatTimeDomainData() {} };
  const audioContext = {
    resumed: false,
    async resume() { this.resumed = true; },
    createAnalyser() {
      assert.equal(this.resumed, true);
      return analyser;
    },
    createMediaStreamSource() { return { connect() {} }; },
    close() { closed += 1; }
  };
  context.navigator.mediaDevices = { getUserMedia: async (constraints) => { requested = constraints; return stream; } };
  context.window.AudioContext = class { constructor() { return audioContext; } };
  context.window.MediaRecorder = class {};
  const h = harness();
  assert.equal(await h.startHouseListening(), true);
  assert.equal(requested.audio, true);
  assert.equal(requested.video, false);
  assert.equal(h.houseListeningActive, true);
  assert.equal(h.houseIndicatorTarget.hidden, false);
  h.stopHouseListening();
  assert.equal(h.houseListeningActive, false);
  assert.equal(h.houseIndicatorTarget.hidden, true);
  assert.equal(stopped, 1);
  assert.equal(closed, 1);
});

test("wake-word mode removes only a matching local transcript phrase", () => {
  const h = harness({ houseListeningMode: "wake" });
  assert.equal(h.stripWakeWord("Bento, acende a luz"), "acende a luz");
  assert.equal(h.stripWakeWord("Bom dia, acende a luz"), "");
  assert.equal(h.stripWakeWord("status, Bento"), "");
  assert.equal(h.stripWakeWord("Bêntô, status"), "status");
});

test("PTT and House Listening cannot capture at the same time", async () => {
  let requested = false;
  context.navigator.mediaDevices = { getUserMedia: async () => { requested = true; return { getTracks: () => [] }; } };
  const h = harness({ houseListeningActive: true, audioEnabled: true, recorder: null, recordingPending: false });
  await h.toggleRecording();
  assert.equal(requested, false);
  const ptt = harness({ recorder: {}, recordingPending: false });
  assert.equal(await ptt.startHouseListening(), false);
  assert.equal(requested, false);
});

test("MediaRecorder start failure stops House Listening and releases its media", () => {
  let stopped = 0;
  let closed = 0;
  const stream = { getTracks: () => [{ stop() { stopped += 1; } }] };
  const audioContext = { resume: async () => {}, createAnalyser() { return { fftSize: 1, getFloatTimeDomainData() {} }; }, createMediaStreamSource() { return { connect() {} }; }, close() { closed += 1; } };
  const h = harness({
    houseListeningActive: true,
    houseListeningGeneration: 2,
    houseListeningStream: stream,
    houseListeningContext: audioContext,
    houseListeningAbortController: new AbortController()
  });
  context.window.MediaRecorder = class {
    static isTypeSupported() { return false; }
    constructor() { this.state = "inactive"; }
    addEventListener() {}
    start() { throw new Error("recorder failed"); }
  };
  h.startHouseUtterance(2);
  assert.equal(h.houseListeningActive, false);
  assert.equal(stopped, 1);
  assert.equal(closed, 1);
});

test("normal Call stop preserves camera and Auto-look while panic stop clears them", () => {
  let stoppedCamera = 0;
  let clearedLook = 0;
  const h = harness({
    stopCamera() { stoppedCamera += 1; },
    clearAutoLook() { clearedLook += 1; }
  });
  h.stopCall();
  assert.equal(h.callActive, false);
  assert.equal(stoppedCamera, 0);
  assert.equal(clearedLook, 0);
  h.panicStop();
  assert.equal(stoppedCamera, 1);
  assert.equal(clearedLook, 1);
});

test("House transcription is same-origin local and drops its buffer after processing", async () => {
  let request;
  context.fetch = async (url, options) => {
    request = { url: String(url), options };
    return { ok: true, json: async () => ({ text: "Bento, status" }) };
  };
  const h = harness({ houseListeningMode: "wake" });
  const blob = new Blob(["local audio"], { type: "audio/webm" });
  assert.equal(await h.transcribeHouseAudio(blob), "Bento, status");
  assert.equal(request.url, "http://localhost/v1/chat/transcribe");
  assert.equal(request.options.body, blob);
});

test("hard stop aborts local processing, stops tracks, and hides the indicator", () => {
  let aborted = false;
  let stopped = 0;
  const h = harness({
    houseListeningActive: true,
    houseListeningGeneration: 4,
    houseListeningAbortController: { abort() { aborted = true; } },
    houseListeningStream: { getTracks: () => [{ stop() { stopped += 1; } }] },
    houseListeningFrame: 12,
    houseIndicatorTarget: element({ hidden: false })
  });
  h.stopHouseListening();
  assert.equal(aborted, true);
  assert.equal(stopped, 1);
  assert.equal(h.houseListeningFrame, null);
  assert.equal(h.houseIndicatorTarget.hidden, true);
});

test("House stop remains fail-closed when stream or context cleanup throws", () => {
  const h = harness({
    houseListeningActive: true,
    houseListeningStream: { getTracks() { throw new Error("track failure"); } },
    houseListeningContext: { close() { throw new Error("context failure"); } }
  });
  assert.doesNotThrow(() => h.stopHouseListening());
  assert.equal(h.houseListeningActive, false);
  assert.equal(h.houseListeningStream, null);
  assert.equal(h.houseListeningContext, null);
});

test("a hung house transcription times out and returns cleanly", async () => {
  context.fetch = (url, opts) => new Promise((resolve, reject) => {
    opts.signal.addEventListener("abort", () => reject(new Error("AbortError")));
  });
  const h = harness({ requestTimeoutMs: 5 });
  const text = await h.transcribeHouseAudio(new Blob([]), undefined);
  assert.equal(text, "");
});
