// Bark-compatible pushes (fork addition). Alerting systems and scripts POST to
// /bark/<key> exactly as they would to a Bark server; the paired iPhone gets an ordinary
// notification from AirSIM, so no separate Bark app is needed.
//
// A device owns several keys, each with a note saying who uses it ("Beacon 告警"), so one
// sender can be revoked without touching the others. The latest pushes are kept here so
// the app can show a history even for notifications swiped away before it was opened.
import { sha256Hex } from "./auth-crypto.mjs";
import { deleteRelayState, readDeviceRecord, readRelayState, writeRelayState } from "./status-store.mjs";

export const MAX_PUSH_KEYS = 50;
export const MAX_PUSH_HISTORY = 200;
export const PUSH_RATE_PER_MINUTE = 60;
const MAX_LABEL_CHARS = 40;
const MAX_TITLE_CHARS = 120;
const MAX_BODY_CHARS = 1500;
const MAX_URL_CHARS = 1000;
const MAX_PUSH_BODY_BYTES = 16 * 1024;
const KEY_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789";
const KEY_LENGTH = 22;
const KEY_PATTERN = /^[A-Za-z0-9]{16,64}$/;
const SOUND_PATTERN = /^[A-Za-z0-9_-]{1,40}$/;
const encoder = new TextEncoder();

/** Bark levels → APNs interruption levels. `critical` needs Apple's critical-alerts
 *  entitlement, which AirSIM does not have: it becomes time-sensitive with the alarm sound. */
export function interruptionLevel(level) {
  const value = String(level ?? "").toLowerCase().replace(/[^a-z]/g, "");
  if (value === "passive") return "passive";
  if (value === "timesensitive" || value === "critical") return "time-sensitive";
  return "active";
}

export function generatePushKey(random = (bytes) => crypto.getRandomValues(bytes)) {
  let key = "";
  // Rejection sampling keeps every character equally likely.
  const limit = 256 - (256 % KEY_ALPHABET.length);
  while (key.length < KEY_LENGTH) {
    for (const byte of random(new Uint8Array(32))) {
      if (byte < limit && key.length < KEY_LENGTH) key += KEY_ALPHABET[byte % KEY_ALPHABET.length];
    }
  }
  return key;
}

export function cleanLabel(value) {
  if (typeof value !== "string") return "";
  return [...value.replace(/[\u0000-\u001f\u007f]/g, " ").trim()].slice(0, MAX_LABEL_CHARS).join("");
}

const listStateKey = (deviceID) => `pushkeys:${deviceID}`;
const lookupStateKey = (hash) => `pushkey:${hash}`;
const historyStateKey = (deviceID) => `pushhistory:${deviceID}`;

async function readJSONState(env, key, fallback) {
  const raw = await readRelayState(env, key);
  if (!raw) return fallback;
  try { return JSON.parse(raw); } catch { return fallback; }
}

async function writeJSONState(env, key, value, ttlSeconds = null) {
  await writeRelayState(env, key, JSON.stringify(value), ttlSeconds);
}

async function keysWithStats(env, keys) {
  return Promise.all(keys.map(async (record) => {
    const lookup = await readJSONState(env, lookupStateKey(await sha256Hex(record.key)), {});
    return { ...record, count: Number(lookup.count) || 0, last_used_at: lookup.last_used_at || null };
  }));
}

/**
 * POST /v1/push-keys/{list|create|update|delete|history|clear-history}, authenticated like
 * every other iPhone → Relay request (device_id + device_secret in the JSON body).
 */
export async function handlePushKeys(request, env, action, deps) {
  const value = await deps.readJSON(request);
  const authenticated = await deps.authenticate(value, env);
  if (authenticated.response) return authenticated.response;
  const deviceID = authenticated.device.device_id;
  const keys = await readJSONState(env, listStateKey(deviceID), []);

  if (action === "history") {
    const items = await readJSONState(env, historyStateKey(deviceID), []);
    return deps.jsonResponse(200, { items });
  }
  if (action === "clear-history") {
    await deleteRelayState(env, historyStateKey(deviceID));
    return deps.jsonResponse(200, { items: [] });
  }
  if (action === "create") {
    const labels = (Array.isArray(value.labels) ? value.labels : [value.label]).map(cleanLabel).filter(Boolean);
    if (!labels.length) return deps.jsonResponse(400, { error: "请填写用途备注" });
    if (labels.length > MAX_PUSH_KEYS || keys.length + labels.length > MAX_PUSH_KEYS) {
      return deps.jsonResponse(409, { error: `最多 ${MAX_PUSH_KEYS} 个推送地址` });
    }
    const now = new Date().toISOString();
    const created = [];
    for (const label of labels) {
      const record = { key: generatePushKey(), label, created_at: now };
      await writeJSONState(env, lookupStateKey(await sha256Hex(record.key)), { device_id: deviceID, count: 0 });
      keys.push(record);
      created.push(record.key);
    }
    await writeJSONState(env, listStateKey(deviceID), keys);
    return deps.jsonResponse(201, { keys: await keysWithStats(env, keys), created });
  }
  if (action === "update" || action === "delete") {
    const index = keys.findIndex((record) => record.key === value.key);
    if (index < 0) return deps.jsonResponse(404, { error: "推送地址不存在" });
    if (action === "update") {
      const label = cleanLabel(value.label);
      if (!label) return deps.jsonResponse(400, { error: "请填写用途备注" });
      keys[index] = { ...keys[index], label };
    } else {
      await deleteRelayState(env, lookupStateKey(await sha256Hex(keys[index].key)));
      keys.splice(index, 1);
    }
    await writeJSONState(env, listStateKey(deviceID), keys);
    return deps.jsonResponse(200, { keys: await keysWithStats(env, keys) });
  }
  if (action !== "list") return deps.jsonResponse(404, { error: "not found" });
  return deps.jsonResponse(200, { keys: await keysWithStats(env, keys) });
}

function barkResponse(status, message, extra = {}) {
  return new Response(JSON.stringify({ code: status, message, timestamp: Math.floor(Date.now() / 1000), ...extra }) + "\n", {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store", "x-content-type-options": "nosniff" },
  });
}

function decodeSegment(value) {
  try { return decodeURIComponent(value.replace(/\+/g, " ")); } catch { return value; }
}

async function readPushParameters(request) {
  if (request.method !== "POST") return {};
  const declared = Number(request.headers.get("content-length") || "0");
  if (declared > MAX_PUSH_BODY_BYTES) throw new RangeError("request body too large");
  const text = await request.text();
  if (encoder.encode(text).byteLength > MAX_PUSH_BODY_BYTES) throw new RangeError("request body too large");
  if (!text.trim()) return {};
  const type = (request.headers.get("content-type") || "").toLowerCase();
  if (type.includes("application/x-www-form-urlencoded")) return Object.fromEntries(new URLSearchParams(text));
  if (type.includes("multipart/form-data")) {
    const form = await new Request("https://form.internal/", { method: "POST", headers: { "content-type": type }, body: text }).formData();
    return Object.fromEntries([...form.entries()].filter(([, v]) => typeof v === "string"));
  }
  const value = JSON.parse(text);
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new TypeError("invalid JSON");
  return value;
}

/**
 * Bark request forms, under /bark: /<key>/<body>, /<key>/<title>/<body>,
 * /<key>/<title>/<subtitle>/<body>, query parameters, and a JSON or form body posted to
 * /<key> or /push (with device_key). Explicit parameters win over path segments.
 */
export function parseBarkRequest(pathname, searchParams, body) {
  const params = { ...Object.fromEntries(searchParams), ...body };
  const segments = pathname.split("/").slice(2).map(decodeSegment);
  let key = segments.shift() || "";
  if (!key || key === "push") key = String(params.device_key ?? params.key ?? "");
  const rest = segments.filter((segment) => segment !== "");
  const fromPath = {};
  if (rest.length === 1) fromPath.body = rest[0];
  if (rest.length === 2) [fromPath.title, fromPath.body] = rest;
  if (rest.length >= 3) [fromPath.title, fromPath.subtitle, fromPath.body] = [rest[0], rest[1], rest.slice(2).join("/")];
  const text = (name, limit) => {
    const raw = params[name] ?? fromPath[name];
    return raw == null ? "" : [...String(raw)].slice(0, limit).join("");
  };
  return {
    key,
    title: text("title", MAX_TITLE_CHARS),
    subtitle: text("subtitle", MAX_TITLE_CHARS),
    body: text("body", MAX_BODY_CHARS) || text("content", MAX_BODY_CHARS),
    group: text("group", 64),
    url: text("url", MAX_URL_CHARS),
    icon: text("icon", MAX_URL_CHARS),
    image: text("image", MAX_URL_CHARS),
    copy: text("copy", MAX_BODY_CHARS),
    sound: text("sound", 40),
    level: text("level", 20),
    badge: Number.parseInt(params.badge, 10),
  };
}

/** The APNs payload for one push; trims the body until the payload fits 4 KB. */
export function barkAPNsPayload(push, id, label, maxBytes = 4096) {
  const level = interruptionLevel(push.level);
  const critical = String(push.level).toLowerCase() === "critical";
  let sound = "default";
  if (push.sound && SOUND_PATTERN.test(push.sound.replace(/\.caf$/i, ""))) {
    sound = push.sound.toLowerCase() === "silence" ? null : `${push.sound.replace(/\.caf$/i, "")}.caf`;
  } else if (critical) {
    sound = "alarm.caf";
  }
  let body = push.body;
  for (;;) {
    // A push with only a title shows it as the body line, like Bark.
    const alert = body
      ? { ...(push.title ? { title: push.title } : {}), ...(push.subtitle ? { subtitle: push.subtitle } : {}), body }
      : { ...(push.subtitle ? { subtitle: push.subtitle } : {}), body: push.title };
    const aps = {
      alert,
      "thread-id": (push.group || `airsim-push-${label}`).slice(0, 64),
      "interruption-level": level,
      "mutable-content": 1,
    };
    if (sound && level !== "passive") aps.sound = sound;
    if (Number.isInteger(push.badge) && push.badge >= 0) aps.badge = push.badge;
    const payload = {
      aps,
      event: "push",
      push: {
        id, label,
        ...(push.group ? { group: push.group } : {}),
        ...(push.url ? { url: push.url } : {}),
        ...(push.image || push.icon ? { image: push.image || push.icon } : {}),
        ...(push.copy ? { copy: push.copy } : {}),
        ...(critical ? { level: "critical" } : {}),
      },
    };
    if (encoder.encode(JSON.stringify(payload)).byteLength <= maxBytes || !body) return payload;
    const chars = [...body];
    body = chars.slice(0, Math.max(0, chars.length - Math.max(40, Math.ceil(chars.length / 5)))).join("") + "…";
  }
}

async function underRateLimit(env, hash, now) {
  const key = `pushrate:${hash}:${Math.floor(now / 60_000)}`;
  const count = Number(await readRelayState(env, key)) || 0;
  if (count >= PUSH_RATE_PER_MINUTE) return false;
  await writeRelayState(env, key, String(count + 1), 120);
  return true;
}

/** GET or POST /bark/... — the Bark-compatible public endpoint. */
export async function handleBarkPush(request, env, url, deps) {
  if (request.method !== "GET" && request.method !== "POST") return barkResponse(405, "method not allowed");
  let body;
  try { body = await readPushParameters(request); }
  catch (error) { return barkResponse(400, error instanceof RangeError ? "request body too large" : "invalid request body"); }
  const push = parseBarkRequest(url.pathname, url.searchParams, body);
  if (!KEY_PATTERN.test(push.key)) return barkResponse(400, "failed to get device key");
  if (!push.body && !push.title) return barkResponse(400, "body is empty");
  const hash = await sha256Hex(push.key);
  const lookup = await readJSONState(env, lookupStateKey(hash), null);
  if (!lookup?.device_id) return barkResponse(400, "failed to get device token: unknown key");
  const device = await readDeviceRecord(env, lookup.device_id);
  if (!device?.alert_token) return barkResponse(503, "device is not registered for notifications");
  const now = Date.now();
  if (!(await underRateLimit(env, hash, now))) return barkResponse(429, "too many pushes, try again in a minute");

  const keys = await readJSONState(env, listStateKey(lookup.device_id), []);
  const label = keys.find((record) => record.key === push.key)?.label || "推送";
  const id = crypto.randomUUID();
  const payload = barkAPNsPayload(push, id, label);
  try {
    await deps.sendAPNs(env, device, device.alert_token, {
      topic: device.bundle_id,
      pushType: "alert",
      priority: payload.aps["interruption-level"] === "passive" ? "5" : "10",
      expiration: Math.floor(now / 1000) + 24 * 60 * 60,
      collapseID: id,
      payload,
    });
  } catch (error) {
    console.error("APNs push delivery failed", error instanceof Error ? error.message.slice(0, 300) : "unknown");
    return barkResponse(502, "APNs delivery failed");
  }
  const receivedAt = new Date(now).toISOString();
  await writeJSONState(env, lookupStateKey(hash), { ...lookup, count: (Number(lookup.count) || 0) + 1, last_used_at: receivedAt });
  const history = await readJSONState(env, historyStateKey(lookup.device_id), []);
  history.unshift({
    id, label, received_at: receivedAt, title: push.title, subtitle: push.subtitle, body: push.body,
    ...(push.group ? { group: push.group } : {}), ...(push.url ? { url: push.url } : {}),
    ...(push.level ? { level: push.level } : {}),
  });
  await writeJSONState(env, historyStateKey(lookup.device_id), history.slice(0, MAX_PUSH_HISTORY));
  return barkResponse(200, "success");
}
