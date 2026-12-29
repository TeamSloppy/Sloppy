import assert from "node:assert/strict";
import { test } from "node:test";
import { ConsoleClient } from "../src/console.mjs";

const challenge = {
  flowID: "private-flow",
  userCode: "TEST-CODE",
  verificationURL: "https://auth.sloppy.team/device",
  expiresIn: 100,
  interval: 5
};
const credentials = { accessToken: "private-access", refreshToken: "private-refresh", expiresIn: 3600 };
const snapshot = {
  account: { id: "alice", email: "alice@example.test", name: "Alice", personalSpaceID: "personal" },
  organizations: [{ id: "team", name: "Example Team" }],
  instances: [
    { id: "home", name: "Home", spaceID: "personal", hostDeviceID: "mac", status: "active", authorityPublicKey: "not-for-renderer" },
    { id: "team-core", name: "Build Core", spaceID: "team", status: "active" },
    { id: "old", name: "Retired Core", status: "revoked" }
  ],
  devices: [{ id: "mac", name: "Mac", accountID: "alice", status: "active", certificateDER: "not-for-renderer" },
    { id: "phone", name: "Phone", accountID: "alice", status: "pending" },
    { id: "shared", name: "Colleague", accountID: "bob", status: "active" }],
  onlineDeviceIDs: ["mac", "phone"],
  grants: [{ signedProposal: "not-for-renderer" }]
};

function fixture(response, initial = null) {
  let time = 100000;
  let saved = initial;
  const calls = [];
  const client = new ConsoleClient({
    now: () => time,
    store: {
      read: async () => saved,
      write: async (value) => { saved = value; },
      clear: async () => { saved = null; }
    },
    fetch: async (url, options) => {
      assert.equal(new URL(url).origin, "https://console.sloppy.team");
      assert.equal(options.redirect, "error");
      assert.equal(options.credentials, "omit");
      const path = new URL(url).pathname;
      calls.push({ path, options });
      return response(path, options);
    }
  });
  return { client, calls, advance: (delta) => { time += delta; }, saved: () => saved };
}

test("signs in using a device code and returns all visible instance metadata", async () => {
  let polls = 0;
  const { client, calls, advance, saved } = fixture((path, options) => {
    if (path.endsWith("/start")) return Response.json(challenge);
    if (path.endsWith("/poll")) {
      assert.equal(JSON.parse(options.body).flowID, challenge.flowID);
      return polls++ === 0 ? Response.json({ status: "pending" }, { status: 202 }) : Response.json(credentials);
    }
    assert.equal(path, "/v1/me");
    assert.equal(options.headers.authorization, "Bearer private-access");
    return Response.json(snapshot);
  });
  assert.equal((await client.loadDirectory()).signedIn, false);
  const started = await client.startSignIn();
  assert.equal(started.signIn.userCode, "TEST-CODE");
  assert.equal(client.verificationPage(), challenge.verificationURL);
  assert(!JSON.stringify(started).includes("private-flow"));
  assert.equal((await client.poll()).signedIn, false);
  assert.equal(calls.length, 1);
  advance(5000);
  assert.equal((await client.poll()).signedIn, false);
  advance(5000);
  const signedIn = await client.poll();
  assert.equal(signedIn.signIn, null);
  assert.equal(signedIn.signedIn, true);
  assert.deepEqual(signedIn.directory.devices, [
    { id: "mac", name: "Mac", status: "active", online: true },
    { id: "phone", name: "Phone", status: "pending", online: false }
  ]);
  assert.deepEqual(signedIn.directory.instances.map(({ name, status, space, host }) => [name, status, space, host]), [
    ["Home", "active", "Personal", "Mac"],
    ["Build Core", "active", "Example Team", ""],
    ["Retired Core", "revoked", "", ""]
  ]);
  assert.equal(saved().refreshToken, "private-refresh");
  assert(!JSON.stringify(signedIn).includes("private-access"));
  assert(!JSON.stringify(signedIn).includes("not-for-renderer"));
});

test("respects a slowed polling interval and expires the authorization code", async () => {
  const { client, calls, advance } = fixture((path) => path.endsWith("start") ? Response.json(challenge) :
    new Response(null, { status: 429, headers: { "retry-after": "13" } }));
  await client.startSignIn();
  advance(5000);
  const state = await client.poll();
  assert.equal(state.signIn.nextPollAt, 118000);
  advance(9000);
  await client.poll();
  assert.equal(calls.length, 2);
  advance(86000);
  assert.equal((await client.poll()).signIn, null);
  assert.equal(client.verificationPage(), null);
});

test("rejects authentication pages outside the configured identity origin", async () => {
  const { client } = fixture(() => Response.json({
    ...challenge, verificationURL: "https://auth.sloppy.team.example.test/device"
  }));
  await assert.rejects(client.startSignIn(), /unexpected sign-in address/);
  assert.equal(client.verificationPage(), null);
});

test("serializes rotation of a saved session and signs out cleanly", async () => {
  const { client, calls, saved } = fixture((path) => {
    if (path.endsWith("/refresh")) return Response.json(credentials);
    if (path.endsWith("/logout")) return new Response(null, { status: 204 });
    return Response.json(snapshot);
  }, { accessToken: "expired", refreshToken: "original", expiresAt: 1 });
  await Promise.all([client.run(() => client.loadDirectory()), client.run(() => client.loadDirectory())]);
  assert.equal(calls.filter(({ path }) => path.endsWith("/refresh")).length, 1);
  assert.equal(saved().refreshToken, "private-refresh");
  assert.equal((await client.run(() => client.signOut())).signedIn, false);
  assert.equal(saved(), null);
});
