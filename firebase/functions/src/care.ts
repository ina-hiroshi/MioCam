import {createHash, randomBytes} from "crypto";
import {getFirestore, FieldValue, Timestamp} from "firebase-admin/firestore";
import type {
  DocumentData, DocumentReference, DocumentSnapshot,
  QueryDocumentSnapshot,
} from "firebase-admin/firestore";
import {getMessaging} from "firebase-admin/messaging";
import type {MulticastMessage} from "firebase-admin/messaging";
import {onDocumentCreated, onDocumentUpdated, onDocumentWritten} from
  "firebase-functions/v2/firestore";
import {onCall, onRequest, HttpsError} from "firebase-functions/v2/https";
import {onSchedule} from "firebase-functions/v2/scheduler";
import {isDocumentId} from "./document-id";

const region = "asia-northeast1";
const heartbeatTimeout = 12 * 60 * 1000;
const eventWindow = 12 * 60 * 60 * 1000;
const multicastLimit = 500;

type EventKind = "cry" | "bark" | "meow";
type CareNotice = {type: "event"; kind: EventKind} |
  {type: "offline"} | {type: "battery"; level: number};

/**
 * トークンと端末ごとの参照に使うハッシュを作る。
 * @param {string} value 元の値
 * @return {string} SHA-256 の16進表現
 */
function digest(value: string) {
  return createHash("sha256").update(value).digest("hex");
}

/**
 * 同じ端末の発行と無効化を直列化する。
 * @param {string | undefined} uid 呼び出し元
 * @param {unknown} deviceId 対象端末
 * @param {string} [token] 発行するトークン
 */
async function replaceWidgetToken(
  uid: string | undefined, deviceId: unknown, token?: string
) {
  if (!uid) throw new HttpsError("unauthenticated", "認証が必要です");
  if (!isDocumentId(deviceId)) {
    throw new HttpsError("invalid-argument", "deviceId が不正です");
  }
  const db = getFirestore();
  const tokens = db.collection("widgetTokens");
  const device = db.collection("widgetTokenDevices")
    .doc(digest(JSON.stringify([uid, deviceId])));
  await db.runTransaction(async (transaction) => {
    const previous = (await transaction.get(device)).get("hash");
    if (previous) transaction.delete(tokens.doc(previous));
    if (token) {
      const hash = digest(token);
      transaction.create(tokens.doc(hash), {
        uid, deviceId, createdAt: FieldValue.serverTimestamp(),
      });
      transaction.set(device, {hash});
    } else {
      transaction.delete(device);
    }
  });
}

export const issueWidgetToken = onCall({region}, async (request) => {
  const token = randomBytes(32).toString("base64url");
  await replaceWidgetToken(request.auth?.uid, request.data?.deviceId, token);
  return {token};
});

export const revokeWidgetToken = onCall({region}, async (request) => {
  await replaceWidgetToken(request.auth?.uid, request.data?.deviceId);
  return {};
});

/**
 * 保存された時刻をミリ秒に変換する。
 * @param {unknown} value 保存値
 * @return {number | null} ミリ秒
 */
function millis(value: unknown) {
  return value instanceof Timestamp ? value.toMillis() : null;
}

/**
 * イベントを公開用の形にする。
 * @param {DocumentData} data 保存されたイベント
 * @return {object | null} イベントの種類と時刻
 */
function publicEvent(data: DocumentData | undefined) {
  const at = millis(data?.occurredAt);
  const kind = data?.kind;
  if (at === null || !isEventKind(kind)) return null;
  return {kind, at};
}

/**
 * 記録できる種類を判定する。
 * @param {unknown} kind イベントの種類
 * @return {boolean} 有効か
 */
function isEventKind(kind: unknown): kind is EventKind {
  return kind === "cry" || kind === "bark" || kind === "meow";
}

/**
 * 有効なリンクの文書 ID とフィールドが一致するかを確かめる。
 * @param {QueryDocumentSnapshot} link 有効なリンクの検索結果
 * @return {boolean} 文書 ID が正規の形式か
 */
function hasCanonicalLinkId(link: QueryDocumentSnapshot) {
  const {monitorUserId, cameraId} = link.data();
  return isDocumentId(monitorUserId) && isDocumentId(cameraId) &&
    link.id === `${monitorUserId}_${cameraId}`;
}

export const widgetSnapshot = onRequest({region}, async (request, response) => {
  response.set("Cache-Control", "no-store");
  if (request.method !== "GET") {
    response.set("Allow", "GET").sendStatus(405);
    return;
  }

  const bearer = /^Bearer ([A-Za-z0-9_-]{43})$/i.exec(
    request.get("Authorization") ?? ""
  );
  const db = getFirestore();
  const uid = bearer && (await db.collection("widgetTokens")
    .doc(digest(bearer[1])).get()).get("uid");
  if (!uid) {
    response.sendStatus(401);
    return;
  }

  const generatedAt = Date.now();
  const cutoff = Timestamp.fromMillis(generatedAt - eventWindow);
  const links = await db.collection("monitorLinks")
    .where("monitorUserId", "==", uid).where("isActive", "==", true).get();
  const sorted = links.docs.filter(hasCanonicalLinkId).sort((a, b) =>
    (millis(a.get("pairedAt")) ?? Infinity) -
    (millis(b.get("pairedAt")) ?? Infinity)
  );
  const ids = new Set(sorted.map((link) => link.get("cameraId")));
  const cameras = await Promise.all([...ids].map(async (id) => {
    const ref = db.collection("cameras").doc(id);
    const camera = (await ref.get()).data();
    if (!camera) return null;

    const events = ref.collection("events");
    const [recent, latest] = await Promise.all([
      events.where("occurredAt", ">=", cutoff)
        .where("occurredAt", "<=", Timestamp.fromMillis(generatedAt))
        .orderBy("occurredAt").get(),
      events.orderBy("occurredAt", "desc").limit(1).get(),
    ]);
    return {
      id,
      name: typeof camera.deviceName === "string" ? camera.deviceName : "",
      isOnline: camera.isOnline === true,
      lastSeenAt: millis(camera.lastSeenAt),
      batteryLevel: Number.isInteger(camera.batteryLevel) ?
        camera.batteryLevel : null,
      lastEvent: publicEvent(latest.docs[0]?.data()),
      events: recent.docs.map((doc) => publicEvent(doc.data()))
        .filter((event) => event !== null),
    };
  }));
  response.json({generatedAt, cameras: cameras.filter((cam) => cam !== null)});
});

/**
 * 生存通知が途絶えたカメラかを判定する。
 * @param {DocumentData} camera カメラの状態
 * @param {Timestamp} cutoff 停止とする境界
 * @return {boolean} 停止にするか
 */
export function isHeartbeatStale(
  camera: DocumentData | undefined, cutoff: Timestamp
) {
  return camera?.isOnline === true &&
    camera.heartbeatAt instanceof Timestamp && camera.heartbeatAt < cutoff;
}

export const detectOfflineCameras = onSchedule({
  schedule: "*/5 * * * *", timeZone: "Asia/Tokyo", region,
}, async () => {
  const db = getFirestore();
  const cutoff = Timestamp.fromMillis(Date.now() - heartbeatTimeout);
  const candidates = await db.collection("cameras")
    .where("isOnline", "==", true).where("heartbeatAt", "<", cutoff).get();
  for (const {ref} of candidates.docs) {
    await db.runTransaction(async (transaction) => {
      const camera = (await transaction.get(ref)).data();
      if (isHeartbeatStale(camera, cutoff)) {
        transaction.update(ref, {isOnline: false});
      }
    });
  }
});

/**
 * カメラの状態変化を通知に変換する。
 * @param {DocumentData} before 更新前
 * @param {DocumentData} after 更新後
 * @return {CareNotice[]} 通知の一覧
 */
export function cameraNotices(before: DocumentData, after: DocumentData) {
  const notices: CareNotice[] = [];
  if (before.isOnline === true && after.isOnline === false &&
    after.heartbeatAt instanceof Timestamp) {
    notices.push({type: "offline"});
  }
  if (after.batteryAlertsEnabled !== false &&
    Number.isInteger(before.batteryLevel) && before.batteryLevel >= 21 &&
    Number.isInteger(after.batteryLevel) && after.batteryLevel <= 20) {
    notices.push({type: "battery", level: after.batteryLevel});
  }
  return notices;
}

type Device = {path: string; token?: unknown; soundAlerts?: unknown};

/**
 * 有効な端末をトークン単位にまとめる。
 * @param {Device[]} devices 有効なリンクを持つ人の端末
 * @param {boolean} soundEvent 音のイベントか
 * @return {Map<string, string[]>} トークンと端末文書のパス
 */
export function collectRecipients(devices: Device[], soundEvent: boolean) {
  const recipients = new Map<string, string[]>();
  for (const {token, path, soundAlerts} of devices) {
    if (typeof token !== "string" || !token ||
      (soundEvent && soundAlerts === false)) continue;
    const paths = recipients.get(token) ?? [];
    paths.push(path);
    recipients.set(token, paths);
  }
  return recipients;
}

/**
 * APNs に渡す通知の本文を組み立てる。
 * @param {string} cameraId カメラの ID
 * @param {string} title カメラ名
 * @param {CareNotice} notice 通知の種類と内容
 * @return {object} FCM メッセージの共通部分
 */
export function buildCareMessage(
  cameraId: string, title: string, notice: CareNotice
): Omit<MulticastMessage, "tokens"> {
  const suffix = notice.type === "event" ? notice.kind : notice.type;
  const alert = {
    title,
    "loc-key": `push_body_${suffix}`,
    "loc-args": notice.type === "battery" ? [String(notice.level)] : [],
  };
  return {
    apns: {payload: {aps: {alert, "sound": "default", "content-available": 1}}},
    data: {type: notice.type, cameraId},
  };
}

/**
 * 無効になったトークンが現在も登録されている場合にだけ端末を消す。
 * @param {DocumentReference} ref 端末文書
 * @param {string} token 送信したトークン
 */
async function removeInvalidDevice(ref: DocumentReference, token: string) {
  await ref.firestore.runTransaction(async (transaction) => {
    const current = await transaction.get(ref);
    if (current.get("token") === token) transaction.delete(ref);
  });
}

/**
 * 有効なリンクの端末へ通知する。
 * @param {string} cameraId カメラの ID
 * @param {DocumentData} camera カメラの状態
 * @param {CareNotice} notice 通知の種類と内容
 */
async function sendCareNotice(
  cameraId: string, camera: DocumentData, notice: CareNotice
) {
  const db = getFirestore();
  const links = await db.collection("monitorLinks")
    .where("cameraId", "==", cameraId).where("isActive", "==", true).get();
  const uids = new Set(links.docs.filter(hasCanonicalLinkId)
    .map((link) => link.get("monitorUserId")));
  const devices = await Promise.all([...uids].map(async (uid) => {
    const snapshot = await db.collection("users").doc(uid)
      .collection("devices").get();
    return snapshot.docs.map((doc) => ({
      path: doc.ref.path, token: doc.get("token"),
      soundAlerts: doc.get("soundAlerts"),
    }));
  }));
  const recipients = collectRecipients(devices.flat(), notice.type === "event");
  const tokens = [...recipients.keys()];
  const title = typeof camera.deviceName === "string" ? camera.deviceName : "";
  const message = buildCareMessage(cameraId, title, notice);
  for (let i = 0; i < tokens.length; i += multicastLimit) {
    const batch = tokens.slice(i, i + multicastLimit);
    try {
      const result = await getMessaging().sendEachForMulticast({
        ...message, tokens: batch,
      });
      await Promise.all(result.responses.map(async ({error}, index) => {
        if (!error) return;
        if (error.code === "messaging/registration-token-not-registered" ||
          error.code === "messaging/invalid-registration-token") {
          const token = batch[index];
          await Promise.all(recipients.get(token)?.map((path) =>
            removeInvalidDevice(db.doc(path), token)
          ) ?? []);
        } else {
          console.warn("見守り通知の送信に失敗しました", cameraId, error.code);
        }
      }));
    } catch (error) {
      console.error("見守り通知の送信または端末の削除に失敗しました", cameraId, error);
    }
  }
}

export const onCareEventCreated = onDocumentCreated({
  document: "cameras/{cameraId}/events/{eventId}", region,
}, async (event) => {
  const kind = event.data?.get("kind");
  if (!isEventKind(kind)) return;
  const camera = (await event.data?.ref.parent.parent?.get())?.data();
  if (!camera || camera.soundAlertsEnabled === false) return;
  await sendCareNotice(event.params.cameraId, camera, {type: "event", kind});
});

export const onCareCameraUpdated = onDocumentUpdated({
  document: "cameras/{cameraId}", region,
}, async (event) => {
  if (!event.data) return;
  const before = event.data.before.data();
  const after = event.data.after.data();
  for (const notice of cameraNotices(before, after)) {
    await sendCareNotice(event.params.cameraId, after, notice);
  }
});

/**
 * 端末の登録時刻を取得する。旧文書は Firestore の更新時刻を使う。
 * @param {DocumentSnapshot} device 端末文書
 * @return {Timestamp | undefined} 端末の登録時刻
 */
function deviceUpdatedAt(device: DocumentSnapshot) {
  const updatedAt = device.get("updatedAt");
  return updatedAt instanceof Timestamp ? updatedAt : device.updateTime;
}

export const onDeviceWritten = onDocumentWritten({
  document: "users/{uid}/devices/{deviceId}", region, retry: true,
}, async (event) => {
  const after = event.data?.after;
  const token = after?.get("token");
  if (!after || typeof token !== "string" || !token ||
    token === event.data?.before.get("token")) return;

  const db = after.ref.firestore;
  const devices = await db.collectionGroup("devices")
    .where("token", "==", token).get();
  let survivor = after.ref;
  for (const {ref} of devices.docs) {
    if (ref.path === after.ref.path ||
      !/^users\/[^/]+\/devices\/[^/]+$/.test(ref.path)) continue;

    const remaining = await db.runTransaction(async (transaction) => {
      const [source, other] = await transaction.getAll(survivor, ref);
      if (source.get("token") !== token) return null;
      if (other.get("token") !== token) return survivor;

      const sourceAt = deviceUpdatedAt(source);
      const otherAt = deviceUpdatedAt(other);
      if (!sourceAt || !otherAt) return survivor;
      // 同時刻なら文書パスで順序を決め、どちらのイベントでも同じ端末を残す。
      const sourceIsOlder = sourceAt.isEqual(otherAt) ?
        source.ref.path < other.ref.path : sourceAt < otherAt;
      transaction.delete(sourceIsOlder ? source.ref : other.ref);
      return sourceIsOlder ? ref : survivor;
    });
    if (!remaining) break;
    survivor = remaining;
  }
});
