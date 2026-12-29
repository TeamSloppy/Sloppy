import test from "node:test";
import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import { confirmHost, instanceAccess, ManagedInstance } from "../src/relay.mjs";

const fingerprint = base64 => createHash("sha256").update(Buffer.from(base64, "base64")).digest("hex");
function setup() {
  const account = { id: randomUUID() };
  const host = { id: randomUUID(), status: "active", certificateDER: Buffer.from("host").toString("base64") };
  const instance = { id: randomUUID(), hostDeviceID: host.id, name: "Team", status: "active",
    hostCertificateFingerprint: fingerprint(host.certificateDER) };
  const identity = { id: randomUUID(), status: "active", accountID: account.id, signingPublicKey: "device-key",
    certificateDER: Buffer.from("device").toString("base64") };
  const grant = { deviceID: identity.id, accountID: account.id, status: "active", signingPublicKey: identity.signingPublicKey,
    certificateFingerprint: fingerprint(identity.certificateDER), instanceID: instance.id, organizationID: randomUUID() };
  const snapshot = { account, instance, host, devices: [identity], grants: [grant] };
  const requests = [];
  const client = {
    inspectInstance: async () => snapshot,
    run: async action => action(),
    proof: async fields => {
      assert.equal(fields.organizationID, grant.organizationID);
      return { proof: { ...fields, expiresAt: Date.now() + 100000 } };
    }
  };
  const bridge = {
    send: async data => {
      requests.push(data);
      if (data.action === "device") return { registration: identity };
      if (data.request) return { response: { status: 200, requestID: data.request.requestID, body: "e30=" } };
      return {};
    },
    close() { this.onDisconnect?.(); }
  };
  const link = "sloppy://console-connect?v=1&instance=" + instance.id + "&host=" + host.id +
    "&fingerprint=" + instance.hostCertificateFingerprint;
  const relay = new ManagedInstance(client, bridge);
  const store = () => ({ read: async () => ({}) });
  return { instance, identity, host, snapshot, grant, link, bridge, requests, relay, store };
}

test("A pin or connection link must identify the exact active host", () => {
  const { instance, link, host } = setup();
  assert(confirmHost(instance.hostCertificateFingerprint, instance));
  assert(confirmHost(link, instance));
  for (const invalid of ["", "no", "f".repeat(64), link + "#bad", link + "&v=1", link.replace(host.id, randomUUID()),
    link.replace(instance.id, randomUUID()), link.replace("sloppy:", "https:")]) {
    assert(!confirmHost(invalid, instance));
  }
});

test("Revoked, unapproved and rotated devices never get an active grant", () => {
  const { snapshot, identity, grant } = setup();
  assert.equal(instanceAccess(snapshot, identity).status, "ready");
  snapshot.devices = [];
  assert.equal(instanceAccess(snapshot, identity).status, "new");
  snapshot.devices = [{ ...identity, status: "revoked" }];
  assert.equal(instanceAccess(snapshot, identity).status, "revoked");
  snapshot.devices = [identity];
  grant.deviceID = randomUUID();
  assert.equal(instanceAccess(snapshot, identity).status, "pending");
  snapshot.host.certificateDER = "MA==";
  assert.throws(() => instanceAccess(snapshot, identity), /certificate/);
});

test("Managed Core only opens after confirmation and preserves proof, query, body and stream scope", async () => {
  const { relay, bridge, instance, store, link, requests } = setup();
  await relay.prepare(instance.id, store);
  await assert.rejects(relay.request("GET", "/v1/config"), /Confirm/);
  await assert.rejects(relay.connect("b".repeat(64)), /does not match/);
  assert.deepEqual(requests.map(item => item.action), ["device"]);
  await relay.connect(link);
  assert.equal(requests.at(-1).request.path, "/v1/auth/me");
  await relay.request("POST", "/v1/projects?active=1", Buffer.from("hello"));
  assert.equal(requests.at(-1).request.body, "aGVsbG8=");
  assert.equal(requests.at(-1).proof.proof.instanceID, instance.id);
  const id = randomUUID().toUpperCase();
  const events = [];
  await relay.stream(id, "open", "/v1/dashboard/terminal/ws", (...event) => events.push(event));
  assert.equal(requests.at(-1).kind, "terminal.stream");
  bridge.onFrame({ streamID: randomUUID(), action: "data", data: "aGk=" });
  bridge.onFrame({ streamID: id, action: "data", data: "aGk=" });
  relay.close();
  assert.deepEqual(events, [["data", "hi"], ["close"]]);
  await assert.rejects(relay.request("GET", "/v1/projects"), /Confirm/);
});
