import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import vm from "node:vm";

const source = readFileSync(new URL("../../app/javascript/controllers/bento_chat_controller.js", import.meta.url), "utf8")
  .replace(/^import .*\n/m, "")
  .replace("export default class extends Controller", "class BentoChatController extends Controller");

const frame = { value: 10 };
const videoStub = {
  created: [],
  create() {
    const video = {
      muted: false,
      playsInline: false,
      srcObject: null,
      readyState: 0,
      videoWidth: 0,
      videoHeight: 0,
      play: async () => {
        video.readyState = 2;
        video.videoWidth = 640;
        video.videoHeight = 480;
      },
      pause() {}
    };
    videoStub.created.push(video);
    return video;
  }
};

const context = vm.createContext({
  Controller: class {},
  AbortController,
  Blob: class { constructor(parts, type) { this.parts = parts; this.type = type; } },
  File: class { constructor(parts, name, options) { this.parts = parts; this.name = name; this.type = options.type; } },
  clearInterval,
  clearTimeout,
  console,
  document: {
    hidden: false,
    visibilityState: "visible",
    querySelector: () => null,
    createElement(tag) {
      if (tag === "video") return videoStub.create();
      if (tag === "canvas") return canvasStub.create();
      return {};
    }
  },
  navigator: { mediaDevices: { getUserMedia: null } },
  setInterval: () => 0,
  clearInterval: () => {},
  setTimeout: () => 0,
  clearTimeout: () => {},
  fetch: async () => ({ ok: true, json: async () => ({}) }),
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

const canvasStub = {
  blobs: 0,
  create() {
    return {
      width: 0,
      height: 0,
      getContext() {
        return {
          drawImage() {},
          getImageData(x, y, w, h) {
            const data = new Uint8ClampedArray(w * h * 4);
            for (let i = 0; i < data.length; i += 4) {
              data[i] = frame.value;
              data[i + 1] = frame.value;
              data[i + 2] = frame.value;
              data[i + 3] = 255;
            }
            return { data };
          }
        };
      },
      toBlob(callback) {
        canvasStub.blobs += 1;
        callback(new Blob(["jpeg"], { type: "image/jpeg" }));
      }
    };
  }
};

function target(extra = {}) {
  return { classList: { toggle() {} }, setAttribute() {}, addEventListener() {}, removeEventListener() {}, ...extra };
}

function makeStream() {
  const stopped = [];
  return {
    stopped,
    stream: {
      getTracks() { return [{ stop() { stopped.push(1); } }]; }
    }
  };
}

function harness(overrides = {}) {
  const h = Object.create(Controller.prototype);
  Object.assign(h, {
    covert: false,
    eyesEnabled: false,
    eyesPending: false,
    eyesGeneration: 0,
    eyesStream: null,
    eyesVideo: null,
    eyesTimer: null,
    eyesInterval: 5,
    eyesThreshold: 0.06,
    eyesBaseline: null,
    eyesFrameCanvas: null,
    eyesLatestFrameBlob: null,
    eyesImageId: null,
    eyesLastSampledAt: null,
    eyesSampleCount: 0,
    eyesChangesCount: 0,
    eyesToggleTarget: target({ dataset: {} }),
    eyesIndicatorTarget: target({ hidden: true, textContent: "" }),
    eyesIntervalTarget: target({ value: "5" }),
    eyesMenuTarget: target(),
    eyesMenuSummaryTarget: target({ focus() {} }),
    eyesStateTarget: target({ textContent: "off" }),
    setEyesState: Controller.prototype.setEyesState,
    setActionState() {},
    consoleLine() {}
  }, overrides);
  return h;
}

function eyesHarness(overrides = {}) {
  const made = makeStream();
  const h = harness({
    ...overrides,
    eyesStream: overrides.eyesStream ?? made.stream
  });
  return { h, made };
}

test("interval preference is bounded and persisted", () => {
  context.window.localStorage.values = { "bento-eyes-interval": "8" };
  assert.equal(Controller.prototype.loadEyesInterval.call({}), 8);
  context.window.localStorage.values = { "bento-eyes-interval": "99" };
  assert.equal(Controller.prototype.loadEyesInterval.call({}), 5);
  context.window.localStorage.values = { "bento-eyes-interval": "1" };
  assert.equal(Controller.prototype.loadEyesInterval.call({}), 5);
  context.window.localStorage.values = { "bento-eyes-interval": "garbage" };
  assert.equal(Controller.prototype.loadEyesInterval.call({}), 5);
});

test("setEyesInterval rejects out-of-range values and reschedules only when active", async () => {
  context.window.localStorage.values = {};
  const h = harness({ eyesEnabled: true, scheduleEyesSample(called = 0) { scheduleCalls += 1; } });
  let scheduleCalls = 0;
  h.scheduleEyesSample = () => { scheduleCalls += 1; };
  h.eyesIntervalTarget.value = "60";
  assert.equal(h.setEyesInterval(), false);
  assert.equal(h.eyesIntervalTarget.value, "5");
  assert.equal(context.window.localStorage.values["bento-eyes-interval"], undefined);
  h.eyesIntervalTarget.value = "8";
  assert.equal(h.setEyesInterval(), true);
  assert.equal(context.window.localStorage.values["bento-eyes-interval"], "8");
  assert.equal(scheduleCalls, 1);
  h.eyesEnabled = false;
  h.eyesIntervalTarget.value = "12";
  assert.equal(h.setEyesInterval(), true);
  assert.equal(scheduleCalls, 1);
});

test("startEyes refuses while Call, House Listening, camera, or recording is active", async () => {
  const cases = [
    { label: "call", overrides: { callActive: true } },
    { label: "house", overrides: { houseListeningActive: true } },
    { label: "camera", overrides: { cameraStream: { getTracks: () => [] } } },
    { label: "recorder", overrides: { recorder: {} } }
  ];
  for (const { overrides } of cases) {
    let calls = 0;
    context.navigator.mediaDevices.getUserMedia = async () => { calls += 1; return { getTracks: () => [] }; };
    const h = harness({ ...overrides, navigate: true });
    assert.equal(await h.startEyes(), false);
    assert.equal(calls, 0);
    assert.equal(h.eyesEnabled, false);
  }
});

test("startEyes takes video-only consent, plays a detached video, and starts sampling", async () => {
  videoStub.created = [];
  let constraints = null;
  context.navigator.mediaDevices.getUserMedia = async (c) => { constraints = c; return made.stream; };
  const { h, made } = eyesHarness();
  assert.equal(await h.startEyes(), true);
  assert.equal(constraints.video, true);
  assert.equal(constraints.audio, false);
  assert.equal(h.eyesEnabled, true);
  assert.equal(h.eyesPending, false);
  assert.notEqual(h.eyesVideo, null);
  assert.equal(h.eyesVideo.muted, true);
  assert.ok(videoStub.created.every((video) => video.srcObject === made.stream));
  assert.ok(made.stream.getTracks().length >= 1);
  h.stopEyes();
  assert.equal(h.eyesTimer, null);
});

test("startEyes refuses without a camera and cleans the toggle state", async () => {
  context.navigator.mediaDevices.getUserMedia = async () => { throw new Error("denied"); };
  const h = harness({});
  assert.equal(await h.startEyes(), false);
  assert.equal(h.eyesEnabled, false);
  assert.equal(h.eyesPending, false);
  assert.equal(h.eyesStream, null);
});

test("runEyesSample records baseline first and only counts real scene changes", async () => {
  videoStub.created = [];
  const { h, made } = eyesHarness();
  h.eyesEnabled = true;
  h.eyesVideo = videoStub.create();
  await h.eyesVideo.play();
  context.document.hidden = false;

  frame.value = 10;
  await h.runEyesSample();
  assert.equal(h.eyesChangesCount, 0);

  frame.value = 10;
  await h.runEyesSample();
  assert.equal(h.eyesChangesCount, 0);
  assert.equal(videoStub.created.length, 1);

  frame.value = 250;
  await h.runEyesSample();
  assert.equal(h.eyesChangesCount, 1);
  assert.ok(h.eyesLatestFrameBlob);
  assert.match(String(h.eyesLatestFrameBlob.name), /^olhar-\d+\.jpg$/);
  assert.equal(canvasStub.blobs >= 2, true);
  h.stopEyes();
});

test("runEyesSample yields to document hidden and releases on stop", async () => {
  const { h, made } = eyesHarness();
  h.eyesEnabled = true;
  h.eyesVideo = videoStub.create();
  await h.eyesVideo.play();
  context.document.hidden = true;
  await h.runEyesSample();
  assert.equal(h.eyesSampleCount, 0);
  context.document.hidden = false;

  h.stopEyes();
  assert.equal(h.eyesEnabled, false);
  assert.equal(h.eyesVideo, null);
  assert.equal(h.eyesStream, null);
  assert.equal(h.eyesBaseline, null);
  assert.equal(h.eyesIndicatorTarget.hidden, true);
  assert.ok(made.stopped.length >= 1, "tracks must be stopped on cleanup");
});

test("scene change diff math distinguishes identical and changed frames", () => {
  const plain = (value) => {
    const out = new Float32Array(4);
    out.fill(value);
    return out;
  };
  assert.equal(Controller.prototype.eyesDiff.call({}, plain(20), plain(20)) < 1e-9, true);
  assert.equal(Controller.prototype.eyesDiff.call({}, plain(0), plain(255)) > 0.99, true);
  assert.equal(Controller.prototype.eyesDiff.call({}, null, plain(20)), 1);
});

test("indicator and toggle expose explicit active state", () => {
  const h = harness({ eyesEnabled: true, eyesInterval: 5, eyesLastSampledAt: "12:00:00" });
  Controller.prototype.setEyesState.call(h);
  assert.equal(h.eyesIndicatorTarget.hidden, false);
  assert.match(h.eyesIndicatorTarget.textContent, /amostrando a cada 5s/);
  assert.match(h.eyesIndicatorTarget.textContent, /12:00:00/);
  h.eyesEnabled = false;
  Controller.prototype.setEyesState.call(h);
  assert.equal(h.eyesIndicatorTarget.hidden, true);
  assert.match(h.eyesStateTarget.textContent, /^off$/);
});

test("panicStop (chat exit) and camera activation tear the vigília down", async () => {
  const { h, made } = eyesHarness();
  context.navigator.mediaDevices = { getUserMedia: async () => made.stream };
  h.stopCamera = () => {};
  h.clearAutoLook = () => {};
  h.stopCall = () => {};
  h.callMuted = false;
  h.setCallState = () => {};
  h.setCallPhase = () => {};
  h.invalidateHistoryRequests = () => {};
  await h.startEyes();
  assert.equal(h.eyesEnabled, true);
  h.panicStop();
  assert.equal(h.eyesEnabled, false);
  assert.equal(h.eyesTimer, null, "timer must be cleared on exit");
  assert.equal(h.eyesStream, null, "stream must be released on exit");
  assert.equal(h.eyesVideo, null, "video element must be dropped on exit");
  assert.equal(h.eyesBaseline, null);
  assert.equal(h.eyesLatestFrameBlob, null, "sampled frame must be dropped on exit");
  assert.ok(made.stopped.length >= 1, "camera tracks must be stopped on exit");

  const { h: h2 } = eyesHarness();
  await h2.startEyes();
  assert.equal(h2.eyesEnabled, true);
  h2.toggleCamera();
  assert.equal(h2.eyesEnabled, false);
});

test("a normal chat submission ends the vigília through stopEyes with cleanup", async () => {
  const { h, made } = eyesHarness();
  context.navigator.mediaDevices = { getUserMedia: async () => made.stream };
  await h.startEyes();
  assert.equal(h.eyesEnabled, true);
  assert.notEqual(h.eyesStream, null);
  assert.notEqual(h.eyesVideo, null);

  let sentBody = null;
  context.fetch = async (_url, options) => {
    sentBody = JSON.parse(options.body);
    return { ok: true, json: async () => ({}) };
  };
  Object.assign(h, {
    uploadingImage: false,
    mode: "smart",
    inputTarget: target({ value: "oi, o que você vê?", disabled: false, focus() {} }),
    stopSpeaking() {},
    clearAutoLook() {},
    runCommand() {},
    showPending() {},
    scrollBottom() {},
    clearPendingImage() {},
    reconcile() {}
  });
  h.send({ preventDefault() {} });
  await new Promise((resolve) => setTimeout(resolve, 0));
  assert.equal(sentBody.messages[0].content, "oi, o que você vê?");

  assert.equal(h.eyesEnabled, false, "sampling must end on submission");
  assert.equal(h.eyesTimer, null, "timer must be cleared");
  assert.equal(h.eyesStream, null, "stream must be released");
  assert.equal(h.eyesVideo, null, "video element must be dropped");
  assert.equal(h.eyesBaseline, null, "baseline must be dropped");
  assert.equal(h.eyesLatestFrameBlob, null, "sampled frame must be dropped");
  assert.equal(h.eyesLastSampledAt, null, "timestamp must be cleared");
  assert.ok(made.stopped.length >= 1, "camera tracks must be stopped");
});

test("captureEyesFrame is the durable adapter boundary and requires a sampled frame", async () => {
  const noFrame = harness({ eyesEnabled: true, eyesLatestFrameBlob: null });
  assert.equal(await noFrame.captureEyesFrame(), null);

  let attached = null;
  const file = new context.File([new context.Blob(["x"], { type: "image/jpeg" })], "olhar-1.jpg", { type: "image/jpeg" });
  const withFrame = harness({
    eyesEnabled: true,
    eyesLatestFrameBlob: file,
    attachImage(f) { attached = f; }
  });
  const result = await withFrame.captureEyesFrame();
  assert.equal(result, file);
  assert.equal(attached, file);
});

test("the vigília path is video-only and never constructs a recorder", () => {
  const body = source.slice(source.indexOf("// --- eyes"), source.indexOf("// --- file sharing tool"));
  assert.doesNotMatch(body, /new (?:window\.)?MediaRecorder/);
  assert.doesNotMatch(body, /getUserMedia\(\{ audio/);
  assert.match(body, /getUserMedia\(\{ video: true, audio: false \}\)/);
  assert.match(body, /never leave the device/);
});