import assert from "node:assert/strict";
import {randomUUID} from "node:crypto";
import {test} from "node:test";
import {setTimeout as delay} from "node:timers/promises";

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
  return raw ? JSON.parse(raw) : undefined;
}

function document(path, {uid, method = "GET", fields, mask = [],
  status = 200} = {}) {
  const query = new URLSearchParams();
  for (const key of mask) query.append("updateMask.fieldPaths", key);
  const body = fields && {fields: Object.fromEntries(
    Object.entries(fields).map(([key, value]) => [key,
      typeof value === "boolean" ? {booleanValue: value} :
        value instanceof Date ? {timestampValue: value.toISOString()} :
          {stringValue: value},
    ])
  )};
  return request(`${firestore}/${path}?${query}`, method,
    uid ? token(uid) : "owner", body, status);
}

async function call(name, uid, data, status = 200) {
  const response = await request(`${functions}/${name}`, "POST",
    uid ? token(uid) : undefined, {data}, status);
  return status === 200 ? response.result : response.error;
}

async function fixture() {
  const id = randomUUID();
  const cameraId = `camera-${id}`;
  const owner = `owner-${id}`;
  const first = `first-${id}`;
  const second = `second-${id}`;
  const camera = `cameras/${cameraId}`;
  const link = (uid) => `monitorLinks/${uid}_${cameraId}`;
  const session = (id) => `${camera}/sessions/${id}`;
  const pair = (uid, pairingCode = code, status = 200) =>
    call("verifyPairingAndCreateLink", uid, {cameraId, pairingCode}, status);
  await document(camera, {
    method: "PATCH",
    fields: {ownerUserId: owner, pairingCode: code, deviceName: "Camera"},
  });
  return {cameraId, owner, first, second, camera, link, session, pair};
}

function createSession(path, uid, pairingCode, monitorDeviceId, status = 200) {
  return document(path, {
    uid, method: "PATCH", status,
    fields: {monitorUserId: uid, monitorDeviceId, pairingCode, status: "waiting"},
  });
}

test("モニターは自分のリンクの無効化と削除だけができる", async () => {
  const {cameraId, first, second, link, pair} = await fixture();
  const path = link(first);
  await document(path, {
    uid: first, method: "PATCH", status: 403,
    fields: {cameraId, monitorUserId: first, isActive: true},
  });
  await pair(first);
  await document(path, {uid: second, status: 403});
  await document(path, {uid: second, method: "DELETE", status: 403});
  await document(path, {
    uid: first, method: "PATCH", status: 403,
    mask: ["cameraId", "isActive"], fields: {cameraId: "other", isActive: false},
  });
  await document(path, {
    uid: first, method: "PATCH", mask: ["isActive"], fields: {isActive: false},
  });
  await document(path, {
    uid: first, method: "PATCH", status: 403,
    mask: ["isActive"], fields: {isActive: true},
  });
  await document(path, {uid: first, method: "DELETE"});
});

test("セッション作成には正しいコードと有効なリンクが必要", async () => {
  const {first, link, session, pair} = await fixture();
  await createSession(session("missing"), first, code, "device", 403);
  await pair(first);
  await createSession(session("wrong-code"), first, "WRONG1", "device", 403);
  await createSession(session("active"), first, code, "device");
  await document(link(first), {
    uid: first, method: "PATCH", mask: ["isActive"], fields: {isActive: false},
  });
  await createSession(session("inactive"), first, code, "device", 403);
});

test("取り消したモニターだけがアクセスを失いコードが変わる", async () => {
  const {cameraId, owner, first, second, camera, session, pair} = await fixture();
  await pair(first);
  await pair(second);
  await document(camera, {uid: first});
  await createSession(session("first"), first, code, "first-device");
  await createSession(session("second"), second, code, "second-device");
  const {pairingCode} = await call("revokeMonitor", owner, {
    cameraId, monitorUserId: first,
  });
  assert.match(pairingCode, /^[A-Z0-9]{6}$/);
  assert.notEqual(pairingCode, code);
  await document(camera, {uid: first, status: 403});
  await document(camera, {uid: second});
  await assertSessionStatus(session("first"), "disconnected");
  await assertSessionStatus(session("second"), "waiting");
  assert.deepEqual(await call("revokeMonitor", owner, {
    cameraId, monitorUserId: first,
  }), {pairingCode});
  const missing = await call("revokeMonitor", owner, {
    cameraId, monitorUserId: `${first}-missing`,
  }, 404);
  assert.equal(missing.status, "NOT_FOUND");
  assert.equal((await document(camera)).fields.pairingCode.stringValue, pairingCode);
  assert.equal((await pair(first, code, 400)).status, "INVALID_ARGUMENT");
  await pair(first, pairingCode);
  await document(camera, {uid: first});
  await createSession(session("second-new"), second, pairingCode, "second-device");
});

for (const name of ["revokeMonitor", "listCameraMonitors", "regeneratePairingCode"]) {
  test(`${name} は認証とカメラの所有権を検証する`, async () => {
    const {cameraId, owner, first} = await fixture();
    const data = {cameraId, monitorUserId: first};
    assert.equal((await call(name, null, data, 401)).status, "UNAUTHENTICATED");
    assert.equal((await call(name, first, data, 403)).status, "PERMISSION_DENIED");
    const invalid = await call(name, owner, {...data, cameraId: "a/b"}, 400);
    assert.equal(invalid.status, "INVALID_ARGUMENT");
    const missing = await call(name, owner, {...data, cameraId: randomUUID()}, 404);
    assert.equal(missing.status, "NOT_FOUND");
  });
}

test("コードの再発行は全員のリンクとセッションを無効にする", async () => {
  const {cameraId, owner, first, second, camera, link, session, pair} =
    await fixture();
  for (const uid of [first, second]) {
    await pair(uid);
    await createSession(session(uid), uid, code, "device");
  }
  const {pairingCode} = await call("regeneratePairingCode", owner, {cameraId});
  assert.match(pairingCode, /^[A-Z0-9]{6}$/);
  assert.notEqual(pairingCode, code);
  assert.equal((await document(camera)).fields.pairingCode.stringValue, pairingCode);
  for (const uid of [first, second]) {
    const linked = await document(link(uid), {uid});
    assert.equal(linked.fields.isActive.booleanValue, false);
    await document(camera, {uid, status: 403});
    await createSession(session(`new-${uid}`), uid, pairingCode, "device", 403);
    await assertSessionStatus(session(uid), "disconnected");
  }
});

test("一覧は有効なモニターだけを名前付きで古い順に返す", async () => {
  const {cameraId, owner, first, second, link} = await fixture();
  const inactive = `inactive-${cameraId}`;
  const old = new Date("2025-01-01T00:00:00Z");
  const recent = new Date("2025-01-02T00:00:00Z");
  for (const [uid, pairedAt, isActive] of [
    [second, recent, true], [inactive, old, false], [first, old, true],
  ]) {
    await document(link(uid), {
      method: "PATCH", fields: {cameraId, monitorUserId: uid, pairedAt, isActive},
    });
  }
  await document(`users/${first}`, {
    method: "PATCH", fields: {displayName: "First monitor"},
  });
  assert.deepEqual(await call("listCameraMonitors", owner, {cameraId}), {
    monitors: [
      {monitorUserId: first, displayName: "First monitor", pairedAt: +old},
      {monitorUserId: second, displayName: null, pairedAt: +recent},
    ],
  });
});

async function sessionStatus(path) {
  return (await document(path)).fields.status.stringValue;
}

async function assertSessionStatus(path, expected) {
  assert.equal(await sessionStatus(path), expected);
}

test("作成トリガーは同じモニター端末の古いセッションだけを切断する",
  async () => {
    const {first, session, pair} = await fixture();
    await pair(first);
    await createSession(session("first"), first, code, "device-a");
    await createSession(session("second"), first, code, "device-b");
    await createSession(session("third"), first, code, "device-b");
    const deadline = Date.now() + 10_000;
    while (await sessionStatus(session("second")) !== "disconnected" &&
      Date.now() < deadline) {
      await delay(200);
    }
    // 3件目のトリガーが2件目を処理した後も、別端末は接続待ちのまま。
    await assertSessionStatus(session("second"), "disconnected");
    await assertSessionStatus(session("first"), "waiting");
    await createSession(session("fourth"), first, code, "device-a");
    const sameDeviceDeadline = Date.now() + 10_000;
    while (await sessionStatus(session("first")) !== "disconnected" &&
      Date.now() < sameDeviceDeadline) {
      await delay(200);
    }
    await assertSessionStatus(session("first"), "disconnected");
    await assertSessionStatus(session("third"), "waiting");
  });
