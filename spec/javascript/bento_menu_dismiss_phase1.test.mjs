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

function target() {
  return { hidden: true, open: false, focused: false, focus() { this.focused = true; }, classList: { toggle() {} }, setAttribute() {} };
}

function harness() {
  const h = Object.create(Controller.prototype);
  let cameraStops = 0;
  Object.assign(h, {
    callActive: false,
    callMuted: false,
    callPanelTarget: target(),
    callButtonTarget: target(),
    cameraPanelTarget: target(),
    cameraTarget: target(),
    cameraStream: null,
    soundMenuTarget: target(),
    soundMenuSummaryTarget: target(),
    houseMenuTarget: target(),
    houseMenuSummaryTarget: target(),
    setCallState: Controller.prototype.setCallState,
    setCallPhase: Controller.prototype.setCallPhase,
    dismissTransientMenus: Controller.prototype.dismissTransientMenus,
    callKeydownHandler: Controller.prototype.callKeydownHandler,
    dismissCall: Controller.prototype.dismissCall,
    dismissCamera: Controller.prototype.dismissCamera,
    setAudioEnabledState() {},
    setHouseState() {},
    stopHouseListening() {},
    cancelRecording() {},
    stopSpeaking() {},
    stopCamera() { cameraStops += 1; h.cameraStream = null; h.cameraPanelTarget.hidden = true; },
    clearAutoLook() {}
  });
  h.cameraStops = () => cameraStops;
  return h;
}

test("outside dismissal closes sound, House, model, Call, and camera popovers", () => {
  const h = harness();
  h.soundMenuTarget.open = true;
  h.houseMenuTarget.open = true;
  h.callActive = true;
  h.cameraStream = { getTracks: () => [] };
  h.cameraPanelTarget.hidden = false;
  assert.equal(h.dismissTransientMenus({ target: { closest: () => null } }), true);
  assert.equal(h.soundMenuTarget.open, false);
  assert.equal(h.houseMenuTarget.open, false);
  assert.equal(h.callActive, false);
  assert.equal(h.cameraStream, null);
  assert.equal(h.cameraPanelTarget.hidden, true);
  assert.equal(h.cameraStops(), 1);
  assert.match(layout, /data-transient-menu="mode"/);
  assert.match(layout, /data-transient-menu="sound"/);
  assert.match(layout, /data-transient-menu="house"/);
  assert.match(layout, /data-transient-menu="call"/);
  assert.match(layout, /data-transient-menu="camera"/);
});

test("each details menu restores focus to its own summary", () => {
  const sound = harness();
  sound.soundMenuTarget.open = true;
  sound.dismissMenus();
  assert.equal(sound.soundMenuSummaryTarget.focused, true);
  assert.equal(sound.houseMenuSummaryTarget.focused, false);

  const house = harness();
  house.houseMenuTarget.open = true;
  house.dismissMenus();
  assert.equal(house.houseMenuSummaryTarget.focused, true);
  assert.equal(house.soundMenuSummaryTarget.focused, false);
});

test("composer, log, and in-panel control clicks do not trigger outside dismissal", () => {
  const h = harness();
  h.soundMenuTarget.open = true;
  h.callActive = true;
  for (const selector of ["#line", "#log", ".camera-panel", "#call-panel", ".option-menu"]) {
    assert.equal(h.dismissTransientMenus({ target: { closest: (value) => value.includes(selector) ? {} : null } }), false);
    assert.equal(h.soundMenuTarget.open, true);
    assert.equal(h.callActive, true);
  }
});

test("Escape closes all open popovers and explicit close actions remain available", () => {
  const h = harness();
  h.soundMenuTarget.open = true;
  h.houseMenuTarget.open = true;
  let prevented = false;
  assert.equal(h.callKeydownHandler({ key: "Escape", preventDefault() { prevented = true; } }), true);
  assert.equal(prevented, true);
  assert.equal(h.soundMenuTarget.open, false);
  assert.equal(h.houseMenuTarget.open, false);
  assert.match(layout, /data-action="click->bento-chat#dismissCall"/);
  assert.match(layout, /data-action="click->bento-chat#dismissCamera"/);
  assert.match(layout, /data-action="click->bento-chat#dismissMenus"/);
});

test("dismiss listeners are removed on disconnect and no focus trap is introduced", () => {
  assert.match(source, /document\.removeEventListener\("keydown", this\.callKeydownHandler\)/);
  assert.match(source, /document\.removeEventListener\("click", this\.callOutsideHandler\)/);
  assert.doesNotMatch(source, /focusTrap|aria-modal/);
});
