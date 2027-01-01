import {randomInt} from "crypto";
import {onSchedule} from "firebase-functions/v2/scheduler";
import {onDocumentCreated} from "firebase-functions/v2/firestore";
import {onCall, HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {FieldValue, Timestamp} from "firebase-admin/firestore";

import {isDocumentId} from "./document-id";

admin.initializeApp();

export {issueWidgetToken, revokeWidgetToken, widgetSnapshot,
  detectOfflineCameras, onCareEventCreated, onCareCameraUpdated,
  onDeviceWritten} from "./care";
export {onSessionDeleted} from "./session-cleanup";

const db = admin.firestore();
const ONE_HOUR_MS = 60 * 60 * 1000;
const FIFTEEN_MINUTES_MS = 15 * 60 * 1000;
const BATCH_LIMIT = 500; // Firestore batch操作の上限

/**
 * Firestore batch操作を500件ごとにチャンク分割して実行
 * @param {admin.firestore.QueryDocumentSnapshot[]} docs 削除対象のドキュメント配列
 * @return {Promise<number>} 削除されたドキュメント数
 */
async function deleteInBatches(
  docs: admin.firestore.QueryDocumentSnapshot[]
): Promise<number> {
  let totalDeleted = 0;
  const chunks: admin.firestore.QueryDocumentSnapshot[][] = [];

  // 500件ごとにチャンクに分割
  for (let i = 0; i < docs.length; i += BATCH_LIMIT) {
    chunks.push(docs.slice(i, i + BATCH_LIMIT));
  }

  // 各チャンクを順次処理
  for (const chunk of chunks) {
    const batch = db.batch();
    chunk.forEach((doc) => {
      batch.delete(doc.ref);
    });
    await batch.commit();
    totalDeleted += chunk.length;
  }

  return totalDeleted;
}

/**
 * 作成から15分以内に `connected` にならなかったセッションを自動削除
 * スケジュール: 15分ごとに実行
 */
export const cleanupStaleSessions = onSchedule(
  {
    schedule: "*/15 * * * *",
    timeZone: "Asia/Tokyo",
    region: "asia-northeast1",
  },
  async () => {
    const now = Date.now();
    const cutoffTime = now - FIFTEEN_MINUTES_MS;

    try {
      // 全カメラのセッションをスキャン
      const sessionsSnapshot = await db.collectionGroup("sessions")
        .where("status", "==", "waiting")
        .where("createdAt", "<",
          admin.firestore.Timestamp.fromMillis(cutoffTime))
        .get();

      const deletedCount = await deleteInBatches(sessionsSnapshot.docs);

      if (deletedCount > 0) {
        console.log(`Deleted ${deletedCount} stale sessions`);
      }
    } catch (error) {
      console.error("Error cleaning up stale sessions:", error);
      throw error;
    }
  }
);

/**
 * 親カメラがオフラインかつlastSeenAtが1時間以上前の孤立したconnectedセッションを削除
 * カメラ・モニター両方クラッシュ時の残存セッションをクリーンアップ
 * スケジュール: 1時間ごとに実行
 */
export const cleanupOrphanedSessions = onSchedule(
  {
    schedule: "0 * * * *",
    timeZone: "Asia/Tokyo",
    region: "asia-northeast1",
  },
  async () => {
    const now = Date.now();
    const cutoffTime = now - ONE_HOUR_MS;

    try {
      const sessionsSnapshot = await db.collectionGroup("sessions")
        .where("status", "==", "connected")
        .get();

      const docsToDelete: admin.firestore.QueryDocumentSnapshot[] = [];
      for (const doc of sessionsSnapshot.docs) {
        // 親カメラドキュメントを取得 (cameras/{cameraId}/sessions/{sessionId})
        const cameraRef = doc.ref.parent.parent;
        if (!cameraRef) continue;

        const cameraDoc = await cameraRef.get();
        if (!cameraDoc.exists) continue;

        const cameraData = cameraDoc.data();
        const isOnline = cameraData?.isOnline === true;
        const lastSeenAt = cameraData?.lastSeenAt as
          admin.firestore.Timestamp | undefined;

        // 親カメラがオフライン AND lastSeenAtが1時間以上前 → 孤立セッションとして削除
        if (!isOnline && lastSeenAt && lastSeenAt.toMillis() < cutoffTime) {
          docsToDelete.push(doc);
        }
      }

      if (docsToDelete.length > 0) {
        const deletedCount = await deleteInBatches(docsToDelete);
        console.log(
          `Deleted ${deletedCount} orphaned sessions (camera offline >1h)`
        );
      }
    } catch (error) {
      console.error(
        "Error cleaning up orphaned sessions:", error
      );
      throw error;
    }
  }
);

/**
 * `disconnected` 状態のセッションを1時間後に自動削除
 * スケジュール: 1時間ごとに実行
 */
export const cleanupDisconnectedSessions = onSchedule(
  {
    schedule: "0 * * * *",
    timeZone: "Asia/Tokyo",
    region: "asia-northeast1",
  },
  async () => {
    const now = Date.now();
    const cutoffTime = now - ONE_HOUR_MS;

    try {
      // 全カメラのセッションをスキャン
      const sessionsSnapshot = await db.collectionGroup("sessions")
        .where("status", "==", "disconnected")
        .where("createdAt", "<",
          admin.firestore.Timestamp.fromMillis(cutoffTime))
        .get();

      const deletedCount = await deleteInBatches(sessionsSnapshot.docs);

      if (deletedCount > 0) {
        console.log(`Deleted ${deletedCount} disconnected sessions`);
      }
    } catch (error) {
      console.error("Error cleaning up disconnected sessions:", error);
      throw error;
    }
  }
);

/**
 * セッション作成時に、同じモニター端末の古いセッションを disconnected に更新
 * 削除ではなくステータス更新にすることで、カメラ側の処理と競合しない
 * カメラの observeConnectedSessions は status==connected のみ返すため、更新により検知される
 */
export const onSessionCreated = onDocumentCreated(
  {
    document: "cameras/{cameraId}/sessions/{sessionId}",
    region: "asia-northeast1",
  },
  async (event) => {
    const snapshot = event.data;
    if (!snapshot) return;

    const newSessionData = snapshot.data();
    const monitorUserId = newSessionData.monitorUserId as string;
    const monitorDeviceId = newSessionData.monitorDeviceId;
    const cameraId = event.params.cameraId;

    if (!monitorUserId || !monitorDeviceId) return;

    try {
      // 同じカメラ内で同じユーザー・端末のセッションを検索
      const existingSessions = await db
        .collection("cameras").doc(cameraId)
        .collection("sessions")
        .where("monitorUserId", "==", monitorUserId)
        .where("monitorDeviceId", "==", monitorDeviceId)
        .get();

      // 遅れて届いたトリガーが新しいセッションを切断しないようにする
      const docsToUpdate = existingSessions.docs.filter(
        (doc: admin.firestore.QueryDocumentSnapshot) =>
          doc.createTime < snapshot.createTime &&
          doc.get("status") !== "disconnected"
      );

      if (docsToUpdate.length > 0) {
        // Firestore batch上限（500件）に合わせてチャンク分割
        for (let i = 0; i < docsToUpdate.length; i += BATCH_LIMIT) {
          const chunk = docsToUpdate.slice(i, i + BATCH_LIMIT);
          const batch = db.batch();
          for (const doc of chunk) {
            batch.update(doc.ref, {status: "disconnected"});
          }
          await batch.commit();
        }
        console.log(
          `onSessionCreated: Updated ${docsToUpdate.length} old sessions ` +
          `to disconnected for user ${monitorUserId} in camera ${cameraId}`
        );
      }
    } catch (error) {
      console.error(
        "onSessionCreated: Error updating old sessions:", error
      );
    }
  }
);

/**
 * ペアリングコードを検証し、monitorLink を作成する Callable Function
 * クライアントが cameras を直接読めない状態で、サーバー側で pairingCode を検証する
 */
export const verifyPairingAndCreateLink = onCall(
  {region: "asia-northeast1"},
  async (request) => {
    if (!request.auth) {
      throw new HttpsError("unauthenticated", "認証が必要です");
    }
    const {cameraId, pairingCode} = (request.data ?? {}) as {
      cameraId?: string;
      pairingCode?: string;
    };
    if (!isDocumentId(cameraId) || !pairingCode ||
      typeof pairingCode !== "string") {
      throw new HttpsError(
        "invalid-argument",
        "cameraId と pairingCode が必要です"
      );
    }

    const cameraRef = db.collection("cameras").doc(cameraId);
    const monitorUserId = request.auth.uid;
    const linkId = `${monitorUserId}_${cameraId}`;
    const links = db.collection("monitorLinks");
    if (!isDocumentId(linkId)) {
      throw new HttpsError("invalid-argument", "cameraId が不正です");
    }
    const result = await db.runTransaction(async (transaction) => {
      const cameraData = (await transaction.get(cameraRef)).data();
      if (!cameraData || cameraData.pairingCode !== pairingCode) {
        throw new HttpsError(
          "invalid-argument",
          "無効なペアリングコードです"
        );
      }
      transaction.set(links.doc(linkId), {
        monitorUserId,
        cameraId,
        cameraDeviceName: cameraData.deviceName ?? "",
        pairedAt: FieldValue.serverTimestamp(),
        isActive: true,
      }, {merge: true});
      return {deviceName: cameraData.deviceName ?? ""};
    });

    // 旧形式の ID で残っている同じカメラへのリンクを無効化する。
    const existing = await links.where("monitorUserId", "==", monitorUserId)
      .where("isActive", "==", true)
      .get();
    const duplicates = existing.docs.filter((doc) =>
      doc.id !== linkId && doc.get("cameraId") === cameraId
    );
    for (let i = 0; i < duplicates.length; i += BATCH_LIMIT) {
      const batch = db.batch();
      for (const doc of duplicates.slice(i, i + BATCH_LIMIT)) {
        batch.update(doc.ref, {isActive: false});
      }
      await batch.commit();
    }
    return result;
  }
);

/**
 * 認証とカメラ ID を検証する
 * @param {string | undefined} uid 呼び出し元の UID
 * @param {unknown} cameraId カメラ ID
 * @return {admin.firestore.DocumentReference} カメラの参照
 */
function cameraReference(uid: string | undefined, cameraId: unknown) {
  if (!uid) throw new HttpsError("unauthenticated", "認証が必要です");
  if (!isDocumentId(cameraId)) {
    throw new HttpsError("invalid-argument", "cameraId が不正です");
  }
  return db.collection("cameras").doc(cameraId);
}

/**
 * カメラの存在と所有者を確認する
 * @param {admin.firestore.DocumentSnapshot} snapshot カメラのスナップショット
 * @param {string | undefined} uid 呼び出し元の UID
 * @return {admin.firestore.DocumentData} カメラのデータ
 */
function ownedCamera(
  snapshot: admin.firestore.DocumentSnapshot,
  uid: string | undefined
) {
  const data = snapshot.data();
  if (!data) throw new HttpsError("not-found", "カメラがありません");
  if (data.ownerUserId !== uid) {
    throw new HttpsError("permission-denied", "カメラの持ち主ではありません");
  }
  return data;
}

/**
 * 前回と異なるペアリングコードを生成する
 * @param {unknown} previous 前回のコード
 * @return {string} 新しいコード
 */
function newPairingCode(previous: unknown): string {
  const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
  let code: string;
  do {
    code = Array.from({length: 6}, () =>
      alphabet[randomInt(alphabet.length)]
    ).join("");
  } while (code === previous);
  return code;
}

/**
 * 対象のセッションを切断し、失敗をログに記録する。
 * @param {admin.firestore.Query} query 対象のセッションを検索するクエリ
 */
async function disconnectSessions(query: admin.firestore.Query) {
  try {
    const snapshot = await query.get();
    const docs = snapshot.docs.filter((doc) =>
      doc.get("status") !== "disconnected"
    );
    for (let i = 0; i < docs.length; i += BATCH_LIMIT) {
      const batch = db.batch();
      for (const doc of docs.slice(i, i + BATCH_LIMIT)) {
        batch.update(doc.ref, {status: "disconnected"});
      }
      await batch.commit();
    }
  } catch (error) {
    console.error("セッションの切断に失敗しました", error);
  }
}

/** カメラにリンクしている有効なモニターをペアリング順に返す */
export const listCameraMonitors = onCall(
  {region: "asia-northeast1"},
  async (request) => {
    const uid = request.auth?.uid;
    const camera = cameraReference(uid, request.data?.cameraId);
    ownedCamera(await camera.get(), uid);
    const links = await db.collection("monitorLinks")
      .where("cameraId", "==", camera.id)
      .where("isActive", "==", true)
      .get();
    const monitors = await Promise.all(links.docs.map(async (link) => {
      const {monitorUserId, pairedAt} = link.data();
      const user = await db.collection("users").doc(monitorUserId).get();
      const displayName = user.get("displayName");
      return {
        monitorUserId,
        displayName: typeof displayName === "string" ? displayName : null,
        pairedAt: pairedAt instanceof Timestamp ?
          pairedAt.toMillis() : null,
      };
    }));
    monitors.sort((a, b) =>
      (a.pairedAt ?? Infinity) - (b.pairedAt ?? Infinity)
    );
    return {monitors};
  }
);

/** 指定したモニターのリンクを無効にしてコードを更新する */
export const revokeMonitor = onCall(
  {region: "asia-northeast1"},
  async (request) => {
    const uid = request.auth?.uid;
    const camera = cameraReference(uid, request.data?.cameraId);
    const monitorUserId = request.data?.monitorUserId;
    const result = await db.runTransaction(async (transaction) => {
      const snapshot = await transaction.get(camera);
      const data = ownedCamera(snapshot, uid);
      const linkId = `${monitorUserId}_${camera.id}`;
      if (!isDocumentId(monitorUserId) || !isDocumentId(linkId)) {
        throw new HttpsError("invalid-argument", "monitorUserId が不正です");
      }
      const link = db.collection("monitorLinks").doc(linkId);
      const linked = (await transaction.get(link)).data();
      if (linked?.cameraId !== camera.id ||
        linked.monitorUserId !== monitorUserId ||
        typeof linked.isActive !== "boolean") {
        throw new HttpsError("not-found", "リンクがありません");
      }
      if (!linked.isActive) return {pairingCode: data.pairingCode};
      const pairingCode = newPairingCode(data.pairingCode);
      transaction.update(link, {isActive: false});
      transaction.update(camera, {pairingCode});
      return {pairingCode};
    });
    await disconnectSessions(camera.collection("sessions")
      .where("monitorUserId", "==", monitorUserId));
    return result;
  }
);

/** カメラの全リンクを無効にしてコードを更新する */
export const regeneratePairingCode = onCall(
  {region: "asia-northeast1"},
  async (request) => {
    const uid = request.auth?.uid;
    const camera = cameraReference(uid, request.data?.cameraId);
    const links = db.collection("monitorLinks")
      .where("cameraId", "==", camera.id)
      .where("isActive", "==", true)
      .limit(BATCH_LIMIT);
    for (;;) {
      const result = await db.runTransaction(async (transaction) => {
        const snapshot = await transaction.get(camera);
        const data = ownedCamera(snapshot, uid);
        const active = await transaction.get(links);
        for (const link of active.docs) {
          transaction.update(link.ref, {isActive: false});
        }
        // カメラ更新用の1件分が空くまでリンクを分割して無効化する。
        if (active.size === BATCH_LIMIT) return null;
        const pairingCode = newPairingCode(data.pairingCode);
        transaction.update(camera, {pairingCode});
        return {pairingCode};
      });
      if (result) {
        await disconnectSessions(camera.collection("sessions"));
        return result;
      }
    }
  }
);
