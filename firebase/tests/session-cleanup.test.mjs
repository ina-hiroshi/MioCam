import assert from "node:assert/strict";
import {randomUUID} from "node:crypto";
import {createRequire} from "node:module";
import {test} from "node:test";
import {setTimeout as delay} from "node:timers/promises";

const require = createRequire(new URL("../functions/package.json", import.meta.url));
const {initializeApp} = require("firebase-admin/app");
const {getFirestore} = require("firebase-admin/firestore");

initializeApp({projectId: "demo-miocam"});
const db = getFirestore();

async function addSession(camera, count) {
  const session = camera.collection("sessions").doc(randomUUID());
  await session.set({status: "disconnected", monitorUserId: "monitor"});
  for (let start = 0; start < count; start += 400) {
    const batch = db.batch();
    for (let i = start; i < Math.min(count, start + 400); i++) {
      batch.set(session.collection("iceCandidates").doc(), {sender: "camera"});
    }
    await batch.commit();
  }
  return session;
}

const remaining = async (session) =>
  (await session.collection("iceCandidates").count().get()).data().count;

async function waitUntilEmpty(session) {
  for (let i = 0; i < 100 && await remaining(session) > 0; i++) await delay(100);
  assert.equal(await remaining(session), 0);
}

test("セッションだけを消しても接続候補が残らない", async () => {
  const camera = db.collection("cameras").doc(randomUUID());
  const deleted = await addSession(camera, 3);
  const kept = await addSession(camera, 2);
  await deleted.delete();
  await waitUntilEmpty(deleted);
  assert.equal(await remaining(kept), 2);
  assert.equal((await kept.get()).exists, true);
});

test("一括操作の上限を超える接続候補も消す", async () => {
  const camera = db.collection("cameras").doc(randomUUID());
  const session = await addSession(camera, 501);
  await session.delete();
  await waitUntilEmpty(session);
});
