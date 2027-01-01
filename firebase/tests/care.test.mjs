import assert from "node:assert/strict";
import {createHash, randomUUID} from "node:crypto";
import {createRequire} from "node:module";
import {test} from "node:test";
import {setTimeout as delay} from "node:timers/promises";
import {
  buildCareMessage, cameraNotices, collectRecipients, isHeartbeatStale,
} from "../functions/lib/care.js";

const require = createRequire(new URL("../functions/package.json", import.meta.url));
const {Timestamp} = require("firebase-admin/firestore");

const project = "demo-miocam";
const firestore = `http://${process.env.FIRESTORE_EMULATOR_HOST}/v1/projects/` +
  `${project}/databases/(default)/documents`;
const functions = `http://127.0.0.1:5001/${project}/asia-northeast1`;
const code = "ABC123";

function token(uid) {
  const encode = (value) => Buffer.from(JSON.stringify(value))
    .toString("base64url");
  const iat = Math.floor(Date.now() / 1000);
  return `${encode({alg: "none", typ: "JWT"})}.${encode({
    sub: uid,
    user_id: uid,
    aud: project,
    iss: `https://securetoken.google.com/${project}`,
    iat,
    exp: iat + 3600,
    firebase: {sign_in_provider: "custom"},
  })}.`;
}

async function request(url, method, bearer, body, expected = 200) {
  const response = await fetch(url, {
    method,
    headers: {
      ...(bearer ? {Authorization: `Bearer ${bearer}`} : {}),
      "Content-Type": "application/json",
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const raw = await response.text();
  assert.equal(response.status, expected, `${method} ${url}: ${raw}`);
  return response.headers.get("content-type")?.includes("application/json") &&
    raw ? JSON.parse(raw) : undefined;
}

function firestoreFields(fields) {
  return Object.fromEntries(Object.entries(fields).map(([key, value]) => [key,
    value === null ? {nullValue: null} :
      typeof value === "boolean" ? {booleanValue: value} :
        typeof value === "number" ? {doubleValue: value} :
          value instanceof Date ? {timestampValue: value.toISOString()} :
            {stringValue: value},
  ]));
}

function document(path, {uid, method = "GET", fields, status = 200} = {}) {
  return request(`${firestore}/${path}`, method, uid ? token(uid) : "owner",
    fields && {fields: firestoreFields(fields)}, status);
}

function serverWrite(path, uid, fields, serverTime, status = 200) {
  const name = `projects/${project}/databases/(default)/documents/${path}`;
  return request(`${firestore}:commit`, "POST", token(uid), {writes: [{
    update: {name, fields: firestoreFields(fields)},
    updateTransforms: [{fieldPath: serverTime, setToServerValue: "REQUEST_TIME"}],
  }]}, status);
}

async function call(name, uid, data, status = 200) {
  const response = await request(`${functions}/${name}`, "POST",
    uid ? token(uid) : undefined, {data}, status);
  return status === 200 ? response.result : response.error;
}

async function fixture() {
  const cameraId = randomUUID();
  const camera = `cameras/${cameraId}`;
  const owner = `owner-${cameraId}`;
  const monitor = `monitor-${cameraId}`;
  await document(camera, {method: "PATCH", fields: {
    ownerUserId: owner, pairingCode: code, deviceName: "Camera",
    pushToken: "private-token", soundAlertsEnabled: false, isOnline: true,
  }});
  const pair = () => call("verifyPairingAndCreateLink", monitor, {
    cameraId, pairingCode: code,
  });
  const revoke = () => call("revokeMonitor", owner, {
    cameraId, monitorUserId: monitor,
  });
  return {cameraId, camera, owner, monitor, pair, revoke};
}

function snapshot(widgetToken, status = 200) {
  return request(`${functions}/widgetSnapshot`, "GET", widgetToken,
    undefined, status);
}

test("イベントと操作は持ち主と有効なモニターだけが読める", async () => {
  const {camera, owner, monitor, pair, revoke} = await fixture();
  const event = `${camera}/events/cry`;
  const control = `${camera}/controls/current`;
  const fields = {kind: "cry", occurredAt: new Date()};
  await serverWrite(event, owner, fields, "createdAt");
  await serverWrite(event, owner, fields, "createdAt", 403);
  await serverWrite(`${camera}/events/invalid`, owner, {
    ...fields, kind: "other",
  }, "createdAt", 403);
  await serverWrite(control, owner, {
    facing: "back", torch: false, soundscape: null, volume: 0,
    requestedBy: owner,
  }, "requestedAt");
  const device = `users/${monitor}/devices/device`;
  await serverWrite(device, monitor, {
    token: "device-token", soundAlerts: false,
  }, "updatedAt");
  await document(device, {uid: monitor});
  await document(device, {uid: owner, status: 403});

  const {token: widgetToken} = await call("issueWidgetToken", monitor, {
    deviceId: "device",
  });
  for (const path of [event, control]) {
    await document(path, {uid: owner});
    await document(path, {uid: monitor, status: 403});
  }
  assert.deepEqual((await snapshot(widgetToken)).cameras, []);

  await pair();
  for (const path of [event, control]) await document(path, {uid: monitor});
  assert.equal((await snapshot(widgetToken)).cameras.length, 1);

  await revoke();
  for (const path of [event, control]) {
    await document(path, {uid: monitor, status: 403});
  }
  assert.deepEqual((await snapshot(widgetToken)).cameras, []);
});

test("旧形式の ID のリンクはウィジェットに出ない", async () => {
  const {cameraId, monitor, pair} = await fixture();
  await document(`monitorLinks/legacy-${cameraId}`, {method: "PATCH", fields: {
    cameraId, monitorUserId: monitor, isActive: true, pairedAt: new Date(0),
  }});
  const {token: widgetToken} = await call("issueWidgetToken", monitor, {
    deviceId: "widget",
  });
  assert.deepEqual((await snapshot(widgetToken)).cameras, []);
  await pair();
  assert.deepEqual((await snapshot(widgetToken)).cameras.map(({id}) => id),
    [cameraId]);
});

test("取り消されたモニターはセッションを削除できる", async () => {
  const {camera, owner, monitor, pair, revoke} = await fixture();
  await pair();
  const session = `${camera}/sessions/session`;
  const candidate = `${session}/iceCandidates/candidate`;
  const fields = {monitorUserId: monitor, pairingCode: code, status: "waiting"};
  await document(session, {uid: monitor, method: "PATCH", fields});
  const iceFields = {candidate: "candidate"};
  await document(candidate, {uid: monitor, method: "PATCH", fields: iceFields});
  await document(candidate, {uid: monitor});
  await document(session, {uid: monitor});
  await document(session, {uid: monitor, method: "PATCH", fields});

  await revoke();
  await document(session, {uid: monitor, status: 403});
  await document(session, {uid: monitor, method: "PATCH", fields, status: 403});
  await document(candidate, {uid: monitor, status: 403});
  await document(candidate, {uid: monitor, method: "PATCH",
    fields: iceFields, status: 403});
  await document(candidate, {uid: monitor, method: "DELETE", status: 403});
  await document(candidate, {uid: owner});
  await document(session, {uid: owner});
  await document(session, {uid: monitor, method: "DELETE"});
  await document(session, {uid: owner, status: 404});
});

test("取り消しの再実行は今のコードを返して残ったセッションを切断する", async () => {
  const {cameraId, camera, owner, monitor, pair, revoke} = await fixture();
  await pair();
  const session = `${camera}/sessions/remaining`;
  const fields = {monitorUserId: monitor, pairingCode: code, status: "waiting"};
  const first = await revoke();
  assert.notEqual(first.pairingCode, code);
  // 前回の切断処理でセッションが残った状態を作る。
  await document(session, {method: "PATCH", fields});
  assert.deepEqual(await revoke(), first);
  assert.equal((await document(session)).fields.status.stringValue, "disconnected");

  const current = await call("regeneratePairingCode", owner, {cameraId});
  assert.notEqual(current.pairingCode, first.pairingCode);
  await document(session, {method: "PATCH", fields});
  assert.deepEqual(await revoke(), current);
  assert.equal((await document(session)).fields.status.stringValue, "disconnected");
});

test("同じ FCM トークンを持つ古い端末文書を消す", async () => {
  const uid = randomUUID();
  const oldAccount = `users/${uid}-old/devices/device`;
  const oldDevice = `users/${uid}/devices/old`;
  const current = `users/${uid}/devices/current`;
  const sharedToken = randomUUID();
  const fields = {token: sharedToken, soundAlerts: true};
  await document(oldAccount, {method: "PATCH",
    fields: {...fields, updatedAt: new Date(1)}});
  await serverWrite(current, uid, fields, "updatedAt");
  // 古い時刻を持つイベントが後から処理されても現在の端末を残す。
  await document(oldDevice, {uid, method: "PATCH",
    fields: {...fields, updatedAt: new Date(2)}});

  const deadline = Date.now() + 15_000;
  for (const path of [oldAccount, oldDevice]) {
    const url = `${firestore}/${path}`;
    for (;;) {
      const response = await fetch(url, {headers: {Authorization: "Bearer owner"}});
      const body = await response.text();
      if (response.status === 404) break;
      assert.equal(response.status, 200, body);
      assert.ok(Date.now() < deadline, `重複した端末文書が残っています: ${path}`);
      await delay(100);
    }
  }
  assert.equal((await document(current, {uid})).fields.token.stringValue, sharedToken);
});

test("操作は全項目と正しい値とサーバー時刻が必要", async () => {
  const {camera, monitor, owner, pair} = await fixture();
  await pair();
  const path = `${camera}/controls/current`;
  const fields = {
    facing: "front", torch: true, soundscape: "whiteNoise", volume: 0.5,
    requestedBy: monitor,
  };
  await serverWrite(path, monitor, fields, "requestedAt");
  for (const torch of [true, false]) {
    await serverWrite(path, monitor, {...fields, facing: "back", torch}, "requestedAt");
    const state = await document(path, {uid: owner});
    assert.equal(state.fields.torch.booleanValue, torch);
  }
  const missingTorch = {...fields};
  delete missingTorch.torch;
  for (const invalid of [
    missingTorch, {...fields, extra: true}, {...fields, facing: "left"},
    {...fields, torch: "true"}, {...fields, soundscape: "rain"},
    {...fields, volume: "0.5"}, {...fields, volume: -0.01},
    {...fields, volume: 1.01}, {...fields, requestedBy: owner},
  ]) {
    await serverWrite(path, monitor, invalid, "requestedAt", 403);
  }
  await document(path, {uid: monitor, method: "PATCH", status: 403,
    fields: {...fields, requestedAt: new Date(0)}});
  await document(path, {uid: monitor, method: "DELETE", status: 403});
  await document(path, {uid: owner, method: "DELETE"});
});

test("ウィジェットトークンは端末ごとに発行・再発行・無効化できる", async () => {
  const {monitor} = await fixture();
  const device = {deviceId: "device"};
  for (const fn of ["issueWidgetToken", "revokeWidgetToken"]) {
    assert.equal((await call(fn, null, device, 401)).status, "UNAUTHENTICATED");
    assert.equal((await call(fn, monitor, {deviceId: "a/b"}, 400)).status,
      "INVALID_ARGUMENT");
  }
  await snapshot(undefined, 401);
  const {token: first} = await call("issueWidgetToken", monitor, device);
  assert.match(first, /^[A-Za-z0-9_-]{43}$/);
  assert.equal(Buffer.from(first, "base64url").length, 32);
  const hash = createHash("sha256").update(first).digest("hex");
  const path = `widgetTokens/${hash}`;
  assert.deepEqual(Object.keys((await document(path)).fields).sort(),
    ["createdAt", "deviceId", "uid"]);
  await document(path, {uid: monitor, status: 403});
  await document(path, {uid: monitor, method: "DELETE", status: 403});
  const response = await fetch(`${functions}/widgetSnapshot`, {
    headers: {Authorization: `Bearer ${first}`},
  });
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("cache-control"), "no-store");
  await request(`${functions}/widgetSnapshot`, "POST", first, undefined, 405);

  const {token: other} = await call("issueWidgetToken", monitor, {
    deviceId: "other",
  });
  const {token: second} = await call("issueWidgetToken", monitor, device);
  assert.notEqual(first, second);
  await snapshot(first, 401);
  await snapshot(second);
  assert.deepEqual(await call("revokeWidgetToken", monitor, device), {});
  await snapshot(second, 401);
  await snapshot(other);
});

test("ウィジェットは公開項目と直近12時間の記録と最新の記録を返す", async () => {
  const {cameraId, camera, owner, monitor, pair} = await fixture();
  await pair();
  const old = new Date(Date.now() - 13 * 60 * 60 * 1000);
  await serverWrite(`${camera}/events/old`, owner, {
    kind: "meow", occurredAt: old,
  }, "createdAt");
  const {token: widgetToken} = await call("issueWidgetToken", monitor, {
    deviceId: "widget",
  });
  const oldSnapshot = await snapshot(widgetToken);
  assert.ok(Number.isInteger(oldSnapshot.generatedAt));
  assert.deepEqual(oldSnapshot.cameras, [{
    id: cameraId, name: "Camera", isOnline: true, lastSeenAt: null,
    batteryLevel: null, lastEvent: {kind: "meow", at: +old}, events: [],
  }]);
  const earlier = new Date(Date.now() - 60_000);
  const later = new Date(Date.now() - 30_000);
  for (const [kind, occurredAt] of [["cry", later], ["bark", earlier]]) {
    await serverWrite(`${camera}/events/${kind}`, owner, {kind, occurredAt},
      "createdAt");
  }
  const [{events, lastEvent}] = (await snapshot(widgetToken)).cameras;
  assert.deepEqual(events, [{kind: "bark", at: +earlier}, {kind: "cry", at: +later}]);
  assert.deepEqual(lastEvent, events[1]);
});

test("生存通知がない旧版や境界時刻のカメラは停止扱いにしない", () => {
  const cutoff = Timestamp.fromMillis(1_000);
  assert.equal(isHeartbeatStale({isOnline: true}, cutoff), false);
  assert.equal(isHeartbeatStale({isOnline: true, heartbeatAt: cutoff}, cutoff), false);
  const old = Timestamp.fromMillis(999);
  assert.equal(isHeartbeatStale({isOnline: false, heartbeatAt: old}, cutoff), false);
  assert.equal(isHeartbeatStale({isOnline: true, heartbeatAt: old}, cutoff), true);
  assert.deepEqual(cameraNotices({isOnline: true}, {isOnline: false}), []);
  assert.deepEqual(cameraNotices({isOnline: true}, {
    isOnline: false, heartbeatAt: old,
  }), [{type: "offline"}]);
});

test("電池残量が20以下に下がったときだけ、指定の形で通知を作る", () => {
  for (const [before, after] of [[19, 18], [20, 20], [20, 21], [22, 21],
    [undefined, 15]]) {
    assert.deepEqual(cameraNotices({batteryLevel: before}, {batteryLevel: after}), []);
  }
  assert.deepEqual(cameraNotices({batteryLevel: 21}, {
    batteryLevel: 20, batteryAlertsEnabled: false,
  }), []);
  assert.deepEqual(cameraNotices({batteryLevel: 21}, {batteryLevel: 20}), [
    {type: "battery", level: 20},
  ]);
  for (const [notice, key, args] of [
    [{type: "battery", level: 20}, "battery", ["20"]],
    [{type: "offline"}, "offline", []],
    ...["cry", "bark", "meow"].map((kind) => [{type: "event", kind}, kind, []]),
  ]) {
    assert.deepEqual(buildCareMessage("camera", "Camera", notice), {
      data: {type: notice.type, cameraId: "camera"},
      apns: {payload: {aps: {
        alert: {title: "Camera", "loc-key": `push_body_${key}`, "loc-args": args},
        sound: "default", "content-available": 1,
      }}},
    });
  }
});

test("音の通知は無効にした端末を除き、トークンごとにまとめる", () => {
  const devices = [
    {path: "a", token: "shared"},
    {path: "b", token: "shared", soundAlerts: true},
    {path: "c", token: "muted", soundAlerts: false},
    {path: "d"},
  ];
  assert.deepEqual([...collectRecipients(devices, true)], [["shared", ["a", "b"]]]);
  assert.deepEqual([...collectRecipients(devices, false)], [
    ["shared", ["a", "b"]], ["muted", ["c"]],
  ]);
});
