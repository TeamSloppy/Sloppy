import test from "node:test";
import assert from "node:assert/strict";
import { deviceInventory, parseAndroid, parseSimulators } from "../src/devices.mjs";

test("Device preview is limited to previously listed, available targets", async () => {
  const android = parseAndroid("List of devices attached\nemulator-5544 device model:Test_Phone\nserial unauthorized\n--unknown device\n");
  assert.deepEqual(android.map(item => [item.name, item.ready]), [["Test Phone", true], ["serial", false]]);
  const udid = "A98A19A2-CC19-47E0-9933-52438234A14A";
  const devices = parseSimulators(JSON.stringify({ devices: { "test.iOS-18-0": [
    { udid, name: "Phone", state: "Booted", isAvailable: true },
    { udid: "other", name: "Invalid", state: "Booted", isAvailable: true }
  ] } }));
  assert.deepEqual(devices.map(item => [item.name, item.ready]), [["Phone", true]]);
  await assert.rejects(deviceInventory().preview("iOS", udid), /Refresh/);
});
