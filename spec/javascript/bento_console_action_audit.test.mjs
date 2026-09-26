import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const layout = readFileSync(new URL("../../app/views/layouts/console.html.erb", import.meta.url), "utf8");
const source = readFileSync(new URL("../../app/javascript/controllers/bento_chat_controller.js", import.meta.url), "utf8");

test("every visible console action is wired to a controller handler", () => {
  const actions = [...new Set([...layout.matchAll(/data-action="[^"]*bento-chat#([A-Za-z0-9_]+)"/g)].map((match) => match[1]))];
  const expected = [
    "captureSnapshot", "requestLook", "toggleAutoLook", "playLastResponse", "toggleCallMute", "send",
    "panicStop", "stopCall", "dismissCall", "dismissCamera", "dismissMenus", "setHouseMode", "configureHouseListening", "toggleHouseListening",
    "pickImageToAttach", "toggleCall", "toggleCamera", "toggleAudio", "toggleSound",
    "toggleSoundMute", "setSoundVolume", "testSound", "clearVisibleHistory", "toggleStealthMode",
    "toggleRecording", "toggleEyes", "setEyesInterval", "toggleEyesReport", "handlePaste",
    "forceSync"
  ];
  assert.deepEqual(actions.sort(), expected.sort());
  for (const action of actions) {
    assert.match(source, new RegExp(`\\n  (?:async )?${action}\\(`), `${action} must have a handler`);
  }
  assert.match(source, /this\.modeTarget\.addEventListener\("change", this\.modeHandler\)/);
  assert.match(source, /setMode\(\)/);
});

test("console audit covers media, sound, history, modes, and absent account/file controls", () => {
  for (const marker of [
    'data-bento-chat-target="cameraPreview"',
    'data-bento-chat-target="houseMenuLabel"',
    'data-bento-chat-target="soundState"',
    'data-bento-chat-target="clearHistory"',
    'data-bento-chat-target="stealthToggle"',
    'id="mode"',
    'data-bento-chat-target="playResponse"',
    'data-bento-chat-target="mic"'
  ]) assert.ok(layout.includes(marker), `layout should include ${marker}`);
  assert.doesNotMatch(layout, /id="(logout|profile|files)"/);
  assert.match(source, /runCommand\(text\)/);
  assert.match(source, /case "\/share"/);
  assert.match(source, /case "\/files"/);
  assert.match(source, /case "\/olhar"/);
});

test("network and media controls expose explicit state transitions", () => {
  for (const marker of [
    "setSoundPlaybackState(controlTarget, true)",
    "setSoundPlaybackState(controlTarget, false)",
    "this.setActionState(this.cameraTarget, \"loading\")",
    "this.setActionState(this.lookRequestTarget, state)",
    "this.setActionState(this.attachTarget, \"loading\")",
    "this.setAudioState(\"TTS local indisponível\")"
  ]) assert.ok(source.includes(marker), `source should include ${marker}`);
});
