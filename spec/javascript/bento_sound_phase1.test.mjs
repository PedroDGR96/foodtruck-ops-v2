import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import vm from "node:vm";

const source = readFileSync(new URL("../../app/javascript/controllers/bento_chat_controller.js", import.meta.url), "utf8")
  .replace(/^import .*\n/m, "")
  .replace("export default class extends Controller", "class BentoChatController extends Controller");
const context = vm.createContext({
  AbortController,
  Controller: class {},
  Blob: class {},
  File: class {},
  AudioContext: class {},
  clearInterval,
  clearTimeout,
  console,
  document: { querySelector: () => null, getElementById: () => null },
  fetch: async () => { throw new Error("fetch should not run"); },
  navigator: {},
  setInterval,
  setTimeout,
  window: {
    AbortController,
    localStorage: {
      getItem(key) { return this.values[key] || null; },
      setItem(key, value) { this.values[key] = value; },
      values: {}
    },
    AudioContext: class {}
  }
});
vm.runInContext(`${source}\nthis.BentoChatController = BentoChatController`, context);
const Controller = context.BentoChatController;

function target(extra = {}) {
  return { classList: { toggle() {} }, setAttribute() {}, addEventListener() {}, removeEventListener() {}, ...extra };
}

function harness(overrides = {}) {
  const h = Object.create(Controller.prototype);
  Object.assign(h, {
    covert: false,
    soundEnabled: false,
    soundMuted: false,
    soundVolume: 0.5,
    soundGeneration: 0,
    soundToggleTarget: target(),
    soundMuteTarget: target({ textContent: "" }),
    soundVolumeTarget: target({ value: "0.5" }),
    soundStateTarget: target({ textContent: "som off" }),
    soundTestTarget: target(),
    playResponseTarget: target(),
    setSoundState: Controller.prototype.setSoundState,
    setAudioState(state) { h.audioState = state; },
    setSoundPlaybackState(target, loading) { if (target) target.disabled = loading; },
    stopSpeaking: Controller.prototype.stopSpeaking,
    playSpeechMedia: async () => false,
    releaseSpeechElement() {},
    consoleLine() {}
  }, overrides);
  return h;
}

test("sound output defaults off and playback is consent-gated", async () => {
  let fetched = false;
  context.fetch = async () => { fetched = true; return { ok: true, arrayBuffer: async () => new ArrayBuffer(0) }; };
  const h = harness({ audioCtx: { state: "running" } });
  await h.speak("não deve tocar");
  assert.equal(fetched, false);
  assert.equal(h.soundEnabled, false);
});

test("sound toggle, mute, volume, and test are explicit and persisted", async () => {
  context.window.localStorage.values = {};
  let played = null;
  let unlocked = 0;
  const h = harness({ speak: (text) => { played = text; }, unlock() { unlocked += 1; return true; }, playTestTone() { played = "tone"; return true; } });
  h.toggleSound();
  assert.equal(h.soundEnabled, true);
  assert.equal(unlocked, 1);
  assert.equal(context.window.localStorage.values["bento-sound-enabled"], "1");
  h.toggleSoundMute();
  assert.equal(h.soundMuted, true);
  h.setSoundVolume(0.25);
  assert.equal(h.soundVolume, 0.25);
  h.toggleSoundMute();
  await h.testSound();
  assert.match(played, /tone/);
});

test("Hear response unlocks persisted sound before attempting playback", async () => {
  context.window.localStorage.values = { "bento-sound-enabled": "1" };
  let unlocked = 0;
  let spoke = null;
  const h = harness({
    soundEnabled: true,
    audioCtx: null,
    lastResponseText: "resposta salva",
    unlock() { unlocked += 1; this.audioCtx = audioContext("suspended"); return true; },
    speak(text) { spoke = text; }
  });
  await h.playLastResponse();
  assert.equal(unlocked, 1);
  assert.equal(spoke, "resposta salva");
});

test("direct Test sound click uses native HTMLAudio even when Web Audio is running", async () => {
  const audio = audioContext("running");
  let native = null;
  context.window.btoa = (value) => Buffer.from(value, "binary").toString("base64");
  context.window.AudioContext = class { constructor() { return audio; } };
  context.window.Audio = class {
    constructor(src) { this.src = src; native = this; }
    play() { return Promise.resolve(); }
    pause() {}
  };
  const h = harness({ soundEnabled: true, audioCtx: null });
  assert.equal(await h.testSound(), true);
  assert.ok(native.src.startsWith("data:audio/wav;base64,"));
  assert.equal(audio.oscillator.started, false);
  assert.equal(h.soundTestTarget.disabled, false);
  assert.match(h.audioState, /tone started \(native\)/);
});

test("Testar falls back to a local Web Audio tone when native playback rejects", async () => {
  let fallback = null;
  context.window.btoa = (value) => Buffer.from(value, "binary").toString("base64");
  context.window.Audio = class {
    constructor(src) { this.src = src; fallback = this; }
    play() { return Promise.reject(new Error("native blocked")); }
    pause() {}
  };
  const h = harness({ soundEnabled: true, audioCtx: audioContext("running") });
  assert.equal(await h.testSound(), true);
  assert.ok(fallback.src.startsWith("data:audio/wav;base64,"));
  assert.match(h.audioState, /tone started \(web audio\)/);
});

test("sound and response controls expose disabled, autoplay, and TTS error states", async () => {
  const disabled = harness({ soundEnabled: false });
  disabled.testSound();
  assert.match(disabled.audioState, /som off/);

  const autoplay = harness({ soundEnabled: true, audioCtx: null, lastResponseText: "resposta", unlock() {} });
  await autoplay.playLastResponse();
  assert.match(autoplay.audioState, /áudio bloqueado/);
  assert.equal(autoplay.playResponseTarget.disabled, false);

  const unavailable = harness({ soundEnabled: true, audioCtx: audioContext() });
  context.fetch = async () => ({ ok: false, status: 503 });
  await unavailable.speak("teste", { control: "soundTest" });
  assert.match(unavailable.audioState, /TTS local indisponível/);
  assert.equal(unavailable.soundTestTarget.disabled, false);
});

function audioContext(state = "running") {
  const audio = {
    state,
    currentTime: 0,
    destination: {},
    resume: async function () { this.state = "running"; },
    decodeAudioData: async () => ({}),
    createGain: () => ({ gain: { value: 1, setValueAtTime() {}, exponentialRampToValueAtTime() {} }, connect() {} }),
    createOscillator: () => ({ frequency: {}, connect() {}, start() { this.started = true; }, stop() {} }),
    createBufferSource: () => ({ connect() {}, start() { this.started = true; } })
  };
  audio.oscillator = { started: false };
  const originalCreateOscillator = audio.createOscillator;
  audio.createOscillator = () => {
    audio.oscillator.started = false;
    const oscillator = originalCreateOscillator();
    const originalStart = oscillator.start;
    oscillator.start = function () { this.started = true; audio.oscillator.started = true; originalStart.call(this); };
    return oscillator;
  };
  return audio;
}

test("pending playback is invalidated by disable", async () => {
  context.window.AudioContext = class {};
  let resolveFetch;
  let started = 0;
  context.fetch = () => new Promise((resolve) => { resolveFetch = resolve; });
  const h = harness({ soundEnabled: true, audioCtx: audioContext() });
  const pending = h.speak("old");
  h.toggleSound();
  resolveFetch({ ok: true, blob: async () => ({ arrayBuffer: async () => new ArrayBuffer(0) }) });
  await pending;
  assert.equal(started, 0);
});

test("late decode and overlapping replies are rejected or superseded", async () => {
  context.window.AudioContext = class {};
  let resolveBuffer;
  let started = 0;
  const audio = audioContext();
  const originalCreate = audio.createBufferSource;
  audio.createBufferSource = () => { const source = originalCreate(); const start = source.start; source.start = () => { started += 1; start.call(source); }; return source; };
  context.fetch = async () => ({ ok: true, blob: async () => ({ arrayBuffer: () => new Promise((resolve) => { resolveBuffer = resolve; }) }), arrayBuffer: async () => new ArrayBuffer(0) });
  const late = harness({ soundEnabled: true, audioCtx: audio });
  const pending = late.speak("late");
  await new Promise((resolve) => setImmediate(resolve));
  late.stopSpeaking();
  resolveBuffer(new ArrayBuffer(0));
  await pending;
  assert.equal(started, 0);

  let resolveFirst;
  let fetchCalls = 0;
  context.fetch = () => {
    fetchCalls += 1;
    if (fetchCalls === 1) return new Promise((resolve) => { resolveFirst = resolve; });
    return Promise.resolve({ ok: true, blob: async () => ({ arrayBuffer: async () => new ArrayBuffer(0) }), arrayBuffer: async () => new ArrayBuffer(0) });
  };
  const overlap = harness({ soundEnabled: true, audioCtx: audio });
  const first = overlap.speak("first");
  const second = overlap.speak("second");
  await second;
  resolveFirst({ ok: true, blob: async () => ({ arrayBuffer: async () => new ArrayBuffer(0) }), arrayBuffer: async () => new ArrayBuffer(0) });
  await first;
  assert.equal(started, 1);
});

test("autoplay rejection and chat cleanup do not start playback", async () => {
  let started = 0;
  const audio = audioContext("suspended");
  audio.resume = async () => { throw new Error("autoplay blocked"); };
  const source = audio.createBufferSource();
  source.start = () => { started += 1; };
  audio.createBufferSource = () => source;
  const h = harness({ soundEnabled: true, audioCtx: audio, inputTarget: target({ value: "hello", disabled: false, focus() {} }), clearAutoLook() {}, postMessage() {} });
  await h.speak("blocked");
  assert.equal(started, 0);
  h.bufferSource = source;
  h.send({ preventDefault() {} });
  assert.equal(h.bufferSource, null);
});
test("disabling or stopping output cancels the active source", () => {
  let stopped = false;
  const h = harness({ bufferSource: { stop() { stopped = true; } } });
  h.stopSpeaking();
  assert.equal(stopped, true);
  assert.equal(h.bufferSource, null);
  h.soundEnabled = true;
  h.toggleSound();
  assert.equal(h.soundEnabled, false);
});

test("a hung speech fetch times out, reports failure, and releases the playback control", async () => {
  context.fetch = (url, opts) => new Promise((resolve, reject) => {
    opts.signal.addEventListener("abort", () => reject(new Error("AbortError")));
  });
  const h = harness({ requestTimeoutMs: 5, soundEnabled: true, soundMuted: false, audioCtx: audioContext("running") });
  await h.speak("teste longo", { control: "soundTest" });
  assert.equal(h.soundTestTarget.disabled, false);
  assert.equal(h.audioState, "falha no áudio local");
});
