import assert from "node:assert/strict";
import { generateKeyPairSync, webcrypto } from "node:crypto";
import test from "node:test";
import worker from "../src/index.mjs";
import { barkAPNsPayload, generatePushKey, interruptionLevel, parseBarkRequest, PUSH_RATE_PER_MINUTE } from "../src/push-keys.mjs";

globalThis.crypto ??= webcrypto;

class MemoryKV {
  constructor() { this.values = new Map(); }
  async get(key) { return this.values.get(key) ?? null; }
  async put(key, value) { this.values.set(key, value); }
  async delete(key) { this.values.delete(key); }
  async list({ prefix = "" } = {}) {
    return { keys: [...this.values.keys()].filter((k) => k.startsWith(prefix)).map((name) => ({ name })), list_complete: true };
  }
}

function environment() {
  const { privateKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
  return {
    DEVICES: new MemoryKV(),
    APNS_TEAM_ID: "TEAMTEST01",
    APNS_KEY_ID: "KEYTEST001",
    APNS_P8: privateKey.export({ type: "pkcs8", format: "pem" }).toString(),
    ALLOWED_BUNDLE_ID: "com.example.airsim",
  };
}

const registration = {
  device_id: "iphone-push", device_secret: "s".repeat(32), voip_token: "a".repeat(64), alert_token: "b".repeat(64),
  bundle_id: "com.example.airsim", environment: "sandbox", relay_url: "https://push.airsim.example",
};
const auth = { device_id: registration.device_id, device_secret: registration.device_secret };

const post = (path, value, type = "application/json") => new Request(`https://push.airsim.example${path}`, {
  method: "POST", headers: { "content-type": type }, body: typeof value === "string" ? value : JSON.stringify(value),
});

async function withAPNs(run) {
  const sent = [];
  const original = globalThis.fetch;
  globalThis.fetch = async (url, options) => { sent.push({ url: String(url), headers: options.headers, payload: JSON.parse(options.body) }); return new Response("", { status: 200 }); };
  try { await run(sent); } finally { globalThis.fetch = original; }
}

async function setup(labels = ["Beacon 告警", "kite 交易"]) {
  const env = environment();
  assert.equal((await worker.fetch(post("/v1/devices/register", registration), env)).status, 200);
  const response = await worker.fetch(post("/v1/push-keys/create", { ...auth, labels }), env);
  assert.equal(response.status, 201);
  const value = await response.json();
  return { env, keys: value.keys, created: value.created };
}

test("several keys are created at once, each with its note", async () => {
  const { env, keys, created } = await setup(["Beacon 告警", "  kite 交易  ", ""]);
  assert.deepEqual(keys.map((k) => k.label), ["Beacon 告警", "kite 交易"]);
  assert.equal(created.length, 2);
  for (const key of created) assert.match(key, /^[A-Za-z0-9]{22}$/);
  assert.notEqual(created[0], created[1]);
  const listed = await (await worker.fetch(post("/v1/push-keys/list", auth), env)).json();
  assert.deepEqual(listed.keys.map((k) => [k.label, k.count]), [["Beacon 告警", 0], ["kite 交易", 0]]);
});

test("managing keys needs the device secret", async () => {
  const { env } = await setup();
  const response = await worker.fetch(post("/v1/push-keys/list", { ...auth, device_secret: "x".repeat(32) }), env);
  assert.equal(response.status, 401);
  assert.equal((await worker.fetch(post("/v1/push-keys/create", { ...auth, labels: ["  "] }), env)).status, 400);
});

test("Beacon's Bark JSON reaches the iPhone as an AirSIM notification", async () => {
  const { env, created } = await setup();
  await withAPNs(async (sent) => {
    const response = await worker.fetch(post(`/bark/${created[0]}`, {
      title: "【严重】节点离线", body: "k8s-w1 NotReady\n持续 5 分钟", group: "Beacon", isArchive: "1",
      level: "critical", sound: "alarm", volume: "6", icon: "https://beacon.example/static/apple-touch-icon.png",
      url: "https://beacon.example/alerts/42",
    }), env);
    assert.equal(response.status, 200);
    const value = await response.json();
    assert.equal(value.code, 200);   // Beacon checks Bark's code field, not only the HTTP status.
    assert.equal(sent.length, 1);
    assert.match(sent[0].url, /^https:\/\/api\.sandbox\.push\.apple\.com\/3\/device\/b{64}$/);
    assert.equal(sent[0].headers["apns-push-type"], "alert");
    const { aps, push, event } = sent[0].payload;
    assert.equal(event, "push");
    assert.deepEqual(aps.alert, { title: "【严重】节点离线", body: "k8s-w1 NotReady\n持续 5 分钟" });
    assert.equal(aps["interruption-level"], "time-sensitive");   // no critical-alerts entitlement
    assert.equal(aps.sound, "alarm.caf");
    assert.equal(aps["thread-id"], "Beacon");
    assert.equal(push.label, "Beacon 告警");
    assert.equal(push.url, "https://beacon.example/alerts/42");
    assert.equal(push.image, "https://beacon.example/static/apple-touch-icon.png");
  });
  const history = await (await worker.fetch(post("/v1/push-keys/history", auth), env)).json();
  assert.equal(history.items.length, 1);
  assert.equal(history.items[0].label, "Beacon 告警");
  assert.equal(history.items[0].body, "k8s-w1 NotReady\n持续 5 分钟");
  const listed = await (await worker.fetch(post("/v1/push-keys/list", auth), env)).json();
  assert.equal(listed.keys[0].count, 1);
  assert.ok(listed.keys[0].last_used_at);
  assert.equal(listed.keys[1].count, 0);
});

test("Bark path and form requests work too", async () => {
  const { env, created } = await setup();
  await withAPNs(async (sent) => {
    const get = await worker.fetch(new Request(`https://push.airsim.example/bark/${created[1]}/${encodeURIComponent("成交")}/${encodeURIComponent("BTC 买入 0.01")}?group=kite&level=passive`), env);
    assert.equal(get.status, 200);
    assert.deepEqual(sent[0].payload.aps.alert, { title: "成交", body: "BTC 买入 0.01" });
    assert.equal(sent[0].payload.aps["interruption-level"], "passive");
    assert.equal(sent[0].payload.aps.sound, undefined);
    const form = await worker.fetch(post("/bark/push", `device_key=${created[1]}&body=hello+world`, "application/x-www-form-urlencoded"), env);
    assert.equal(form.status, 200);
    assert.deepEqual(sent[1].payload.aps.alert, { body: "hello world" });
  });
});

test("unknown or deleted keys are refused like Bark refuses them", async () => {
  const { env, created } = await setup();
  await withAPNs(async (sent) => {
    const unknown = await worker.fetch(post(`/bark/${"Z".repeat(22)}`, { body: "x" }), env);
    assert.equal(unknown.status, 400);
    assert.equal((await unknown.json()).code, 400);
    const deleted = await worker.fetch(post("/v1/push-keys/delete", { ...auth, key: created[0] }), env);
    assert.deepEqual((await deleted.json()).keys.map((k) => k.label), ["kite 交易"]);
    assert.equal((await worker.fetch(post(`/bark/${created[0]}`, { body: "x" }), env)).status, 400);
    assert.equal((await worker.fetch(post(`/bark/${created[1]}`, {}), env)).status, 400);   // empty push
    assert.equal(sent.length, 0);
  });
});

test("a note can be renamed and history cleared", async () => {
  const { env, created } = await setup();
  const renamed = await (await worker.fetch(post("/v1/push-keys/update", { ...auth, key: created[1], label: "量化交易" }), env)).json();
  assert.equal(renamed.keys[1].label, "量化交易");
  await withAPNs(async () => { await worker.fetch(post(`/bark/${created[1]}`, { body: "x" }), env); });
  assert.equal((await (await worker.fetch(post("/v1/push-keys/history", auth), env)).json()).items[0].label, "量化交易");
  await worker.fetch(post("/v1/push-keys/clear-history", auth), env);
  assert.deepEqual((await (await worker.fetch(post("/v1/push-keys/history", auth), env)).json()).items, []);
});

test("one key cannot flood the phone", async () => {
  const { env, created } = await setup();
  await withAPNs(async (sent) => {
    for (let i = 0; i < PUSH_RATE_PER_MINUTE; i += 1) {
      assert.equal((await worker.fetch(post(`/bark/${created[0]}`, { body: `n${i}` }), env)).status, 200);
    }
    assert.equal((await worker.fetch(post(`/bark/${created[0]}`, { body: "over" }), env)).status, 429);
    assert.equal((await worker.fetch(post(`/bark/${created[1]}`, { body: "other key" }), env)).status, 200);
    assert.equal(sent.length, PUSH_RATE_PER_MINUTE + 1);
  });
});

test("payload helpers: levels, sounds, long bodies, key alphabet", () => {
  assert.equal(interruptionLevel("timeSensitive"), "time-sensitive");
  assert.equal(interruptionLevel("critical"), "time-sensitive");
  assert.equal(interruptionLevel(undefined), "active");
  const silent = barkAPNsPayload(parseBarkRequest("/bark/k", new URLSearchParams(), { body: "x", sound: "silence" }), "id", "t");
  assert.equal(silent.aps.sound, undefined);
  const long = barkAPNsPayload({ ...parseBarkRequest("/bark/k", new URLSearchParams(), {}), body: "长".repeat(1500) }, "id", "t");
  assert.ok(new TextEncoder().encode(JSON.stringify(long)).byteLength <= 4096);
  assert.ok(long.aps.alert.body.endsWith("…"));
  let i = 0;
  const key = generatePushKey((bytes) => bytes.map(() => (i++ * 37) % 256));
  assert.match(key, /^[A-HJ-NP-Za-km-np-z2-9]{22}$/);
});
