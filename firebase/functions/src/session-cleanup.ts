import {getFirestore} from "firebase-admin/firestore";
import {onDocumentDeleted} from "firebase-functions/v2/firestore";

const BATCH_LIMIT = 500; // Firestore batch操作の上限

/**
 * セッションが消えたら、残った接続候補（iceCandidates）を消す。
 * 候補には IP アドレスが含まれるため、どの経路で消えた場合も残さない。
 */
export const onSessionDeleted = onDocumentDeleted({
  document: "cameras/{cameraId}/sessions/{sessionId}",
  region: "asia-northeast1",
  retry: true,
}, async (event) => {
  if (!event.data) return;
  for (;;) {
    const snapshot = await event.data.ref
      .collection("iceCandidates")
      .limit(BATCH_LIMIT)
      .get();
    if (snapshot.size === 0) return;
    const batch = getFirestore().batch();
    snapshot.forEach((doc) => batch.delete(doc.ref));
    await batch.commit();
    if (snapshot.size < BATCH_LIMIT) return;
  }
});
