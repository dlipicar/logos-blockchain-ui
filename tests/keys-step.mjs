// Advanced setup's keys step opens with the generated keys already listed:
// never on an empty list, a spinner or "could not be listed". A recorder in the
// app notes what the step holds the moment it becomes visible.
// Run with `nix run .#ui-tests`.
import { resolve } from "node:path";

const root = process.env.LOGOS_QT_MCP || new URL("../result-mcp", import.meta.url).pathname;
const { test, run } = await import(resolve(root, "test-framework/framework.mjs"));

const PEER = "/ip4/203.0.113.10/udp/3000/quic-v1/p2p/12D3KooWh82pJGF9p7kpzb6eU326EFZf2cDnimbTFVeJtx1qtBmU";

async function find(app, objectName) {
  const match = ((await app.inspector.send("findByProperty", { property: "objectName", value: objectName })).matches ?? [])[0];
  if (!match) throw new Error(`no object named ${objectName}`);
  return match;
}

async function click(app, objectName) {
  const res = await app.inspector.send("click", { objectId: (await find(app, objectName)).id });
  if (res.error) throw new Error(`click ${objectName}: ${res.error}`);
}

async function evalOn(app, objectName, expression) {
  const res = await app.inspector.send("evaluate", { objectId: (await find(app, objectName)).id, expression });
  if (res.error) throw new Error(res.error);
  return res.result;
}

async function waitVisible(app, objectName, timeout = 15000) {
  await app.waitFor(async () => {
    if (await evalOn(app, objectName, "visible") !== true) throw new Error(`${objectName} hidden`);
  }, { timeout, interval: 200, description: `${objectName} to show` });
}

test("keys step: opens with the generated keys listed", async (app) => {
  await app.waitFor(async () => { await find(app, "tabSettings"); },
                    { timeout: 60000, interval: 500, description: "the view to load" });
  await click(app, "tabSettings");
  await click(app, "startNewNodeButton");
  await waitVisible(app, "advancedSetupButton");
  await click(app, "advancedSetupButton");
  await waitVisible(app, "setupGenerateCard");
  await click(app, "setupGenerateCard");
  await click(app, "onboardingAdvanceButton");
  await waitVisible(app, "networkPeersField");
  const field = await find(app, "networkPeersField");
  const set = await app.inspector.send("setProperty", { objectId: field.id, property: "text", value: PEER });
  if (set.error) throw new Error(set.error);

  // Scope is the keys step; its id depends on which context evaluate gets.
  const installed = await evalOn(app, "onboardingKeysStep", `(function () {
    var step = typeof keysStep !== "undefined" ? keysStep : root;
    if (step.objectName !== "onboardingKeysStep") return "wrong object: " + step.objectName;
    var probe = Qt.createQmlObject('import QtQuick; QtObject { objectName: "keysStepProbe"; property var seen: [] }', step);
    step.visibleChanged.connect(function () {
      if (step.visible)
        probe.seen = probe.seen.concat([{ keys: step.keys.length, loading: step.keysLoading }]);
    });
    return "ok";
  })()`);
  if (installed !== "ok") throw new Error(`recorder: ${installed}`);

  await click(app, "onboardingAdvanceButton");
  await waitVisible(app, "onboardingKeysStep", 30000);

  const seen = await evalOn(app, "keysStepProbe", "JSON.stringify(seen)");
  const first = JSON.parse(seen)[0];
  if (!first) throw new Error("the recorder saw no change");
  if (first.keys === 0 || first.loading)
    throw new Error(`keys step opened before its keys were listed: ${seen}`);
  if (await evalOn(app, "keysNotListedText", "visible") === true)
    throw new Error("\"could not be listed\" is shown");
});

run();
