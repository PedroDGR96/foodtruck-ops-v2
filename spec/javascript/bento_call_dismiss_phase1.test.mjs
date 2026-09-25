import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import vm from "node:vm";

const source = readFileSync(new URL("../../app/javascript/controllers/bento_chat_controller.js", import.meta.url), "utf8")
  .replace(/^import .*\n/m, "")
  .replace("export default class extends Controller", "class BentoChatController extends Controller");
const layout = readFileSync(new URL("../../app/views/layouts/console.html.erb", import.meta.url), "utf8");
const context = vm.createContext({ Controller: class {}, console, document: {}, navigator: {}, window: {} });
vm.runInContext(`${source}\nthis.BentoChatController = BentoChatController`, context);
const Controller = context.BentoChatController;

function element() {
  return { hidden: true, focused: false, focus() { this.focused = true; }, classList: { toggle() {} }, setAttribute() {} };
}

function harness() {
  const h = Object.create(Controller.prototype);
  let stopped = 0;
  Object.assign(h, {
    callActive: false,
    callMuted: false,
    callPhase: "ready",
    callButtonTarget: element(),
    callPanelTarget: element(),
    callStateTarget: element(),
    cameraPanelTarget: element(),
    cameraTarget: element(),
    soundMenuTarget: { open: false },
    houseMenuTarget: { open: false },
    callRecordingTarget: element(),
    callListeningTarget: element(),
    callSpeakingTarget: element(),
    setCallState: Controller.prototype.setCallState,
    setCallPhase: Controller.prototype.setCallPhase,
    toggleCall: Controller.prototype.toggleCall,
    dismissCall: Controller.prototype.dismissCall,
    callOutsideHandler: Controller.prototype.callOutsideHandler,
    callKeydownHandler: Controller.prototype.callKeydownHandler,
    dismissTransientMenus: Controller.prototype.dismissTransientMenus,
    dismissMenus: Controller.prototype.dismissMenus,
    dismissCamera: Controller.prototype.dismissCamera,
    setAudioEnabledState() {},
    setHouseState() {},
    stopHouseListening() { stopped += 1; },
    cancelRecording() {},
    stopSpeaking() {},
    stopCamera() { stopped += 100; },
    clearAutoLook() { stopped += 1000; }
  });
  h.stopped = () => stopped;
  return h;
}

test("Call opens without media or a blocking overlay", () => {
  const h = harness();
  h.toggleCall();
  assert.equal(h.callActive, true);
  assert.equal(h.callPanelTarget.hidden, false);
  assert.doesNotMatch(layout, /class="[^"]*(overlay|modal|backdrop)[^"]*"/);
  assert.doesNotMatch(source, /focusTrap|aria-modal/);
});

test("composer controls remain interactive and outside dismissal closes Call", () => {
  const h = harness();
  h.toggleCall();
  assert.equal(h.callOutsideHandler({ target: { closest: () => ({}) } }), false);
  assert.equal(h.callActive, true);
  assert.equal(h.callOutsideHandler({ target: { closest: () => null } }), true);
  assert.equal(h.callActive, false);
  assert.equal(h.stopped(), 1);
});

test("Escape and explicit close dismiss Call and return focus", () => {
  const escape = harness();
  escape.toggleCall();
  let prevented = false;
  assert.equal(escape.callKeydownHandler({ key: "Escape", preventDefault() { prevented = true; } }), true);
  assert.equal(prevented, true);
  assert.equal(escape.callActive, false);
  assert.equal(escape.callButtonTarget.focused, true);

  const close = harness();
  close.toggleCall();
  assert.equal(close.dismissCall(), true);
  assert.equal(close.callActive, false);
  assert.equal(close.callButtonTarget.focused, true);
  assert.equal(close.stopped(), 1);
});

test("Call has an explicit accessible close control and preserves independent media", () => {
  assert.match(layout, /data-bento-chat-target="callClose"/);
  assert.match(layout, /data-action="click->bento-chat#dismissCall"/);
  assert.match(layout, /aria-label="fechar chamada"/);
  const stopCall = source[/  stopCall\(\) \{\n(.*?)\n  \}\n\n  toggleCallMute/m, 1];
  assert.doesNotMatch(stopCall, /stopCamera|clearAutoLook/);
  assert.match(source, /document\.addEventListener\("keydown", this\.callKeydownHandler\)/);
  assert.match(source, /document\.removeEventListener\("keydown", this\.callKeydownHandler\)/);
  assert.match(source, /document\.addEventListener\("click", this\.callOutsideHandler\)/);
  assert.match(source, /document\.removeEventListener\("click", this\.callOutsideHandler\)/);
});
