# MioCam 3.0.0 の取り決め
iOS 16 以上、Swift 5.9、SwiftUI。iOS 17 以上の API は `if #available` で囲む。型は `MioCam/Models/CareModels.swift` と `CameraModel.swift` にある（変えない）。

## Firestore
- `cameras/{id}`：カメラ本人だけが書く。`heartbeatAt`（サーバー時刻）、`facing`、`isTorchOn`、`isTorchAvailable`、`soundscape`（停止中はフィールドを消す）、`soundscapeVolume`、`soundAlertsEnabled`、`batteryAlertsEnabled`（無い値は true）。
  - 生存の通知：カメラは5分ごとに `heartbeatAt`・`lastSeenAt`・`isOnline:true`・`batteryLevel` をまとめて1回書く。サーバーは12分（2回分の欠落と遅れ）更新がないとき `isOnline:false` にする。**`heartbeatAt` が無いカメラは旧版なので、絶対に対象にしない。**
- `cameras/{id}/events/{eventId}`：`{kind: "cry"|"bark"|"meow", occurredAt: timestamp, createdAt: サーバー時刻}`。作成と削除はカメラの持ち主だけ、更新は不可。読めるのは持ち主と、有効な monitorLink を持つ人。音は保存しない。
- `cameras/{id}/controls/current`：`{facing: "back"|"front", torch: bool, soundscape: "lullaby"|"whiteNoise"|null, volume: 0..1, requestedBy: uid, requestedAt: サーバー時刻}`。有効なリンクを持つ人と持ち主が set（全項目）できる。読めるのも同じ人。削除は持ち主だけ。カメラは起動時にこの文書を消してから監視し、前回の依頼を適用しない。適用後の実際の状態は `cameras/{id}` に書く。画面は `cameras/{id}` の値を表示する。
- `users/{uid}/devices/{deviceId}`：`{token: FCMトークン, soundAlerts: bool, updatedAt}`。本人だけが読み書き。モニターとして使う端末だけが登録し、カメラとして使い始めた端末は自分の文書を消す（自分のカメラの通知を自分で鳴らさないため）。deviceId は `UIDevice.current.identifierForVendor`。
- `widgetTokens/{SHA-256の16進}`：`{uid, deviceId, createdAt}`。クライアントからは一切読み書きできない。

## Cloud Functions（asia-northeast1）
- onCall `issueWidgetToken` {deviceId} → {token}。32バイトの乱数（base64url）。保存は SHA-256 だけ。同じ uid・deviceId の古いものは消す。未認証は unauthenticated、deviceId が文書IDとして不正なら invalid-argument。
- onCall `revokeWidgetToken` {deviceId} → {}。
- onRequest `widgetSnapshot`：GET のみ。`Authorization: Bearer <token>`。無い・違うときは 401。応答（`Cache-Control: no-store`）：
  `{"generatedAt": ms, "cameras": [{"id","name","isOnline": bool,"lastSeenAt": ms|null,"batteryLevel": int|null,"lastEvent": {"kind","at": ms}|null,"events": [{"kind","at": ms}]}]}`
  対象はその uid の有効なリンクのカメラだけ。events は直近12時間を古い順。lastEvent は期間を問わず最新。並びは pairedAt の古い順。pairingCode や pushToken などは返さない。
- events の作成時：soundAlertsEnabled が false でなければ、有効なリンクを持つ人の devices（soundAlerts が false でないもの）へ通知。
- cameras の更新時：`isOnline` が true→false になったら停止の通知。`batteryLevel` が 20 以下へ下がった瞬間（前が 21 以上）に batteryAlertsEnabled が false でなければ電池低下の通知。20 は iOS が低電力モードを勧める残量。isOnline の通知は heartbeatAt があるカメラだけ。
- 通知の形：`notification` は使わず apns.payload.aps に `alert: {title: カメラ名, "loc-key": キー, "loc-args": [...]}`、`sound: "default"`、`content-available: 1`。data は `{type: "event"|"offline"|"battery", cameraId}`。キーは `push_body_cry` `push_body_bark` `push_body_meow` `push_body_offline` `push_body_battery`（引数は残量の数字の文字列1つ）。無効なトークン（registration-token-not-registered、invalid-registration-token）の文書は消す。

## アプリの受け渡し
- `KeychainWidgetCredential`（`Shared/WidgetCredential.swift`、アプリとウィジェットの両方に入る）：共有キーチェーン（`$(AppIdentifierPrefix)com.itoguchi.MioCam.shared`、AfterFirstUnlockThisDeviceOnly）に token を保存・読み出し・削除する。App Group は使わない。
- `WidgetSync`（`MioCam/Services/Widget/WidgetSync.swift`）：`static let shared`、`func enable() async`（token が無ければ issueWidgetToken を呼び保存し、reload）、`func disable() async`（revoke と削除、reload）、`func reload()`（WidgetCenter の全タイムライン更新）。
- URL：`miocam://camera/<cameraId>` でそのカメラのライブを開く。`miocam://records` で記録を開く。
- `LiveSession`（`MioCam/ViewModels/LiveSession.swift`、@MainActor ObservableObject）：接続・再接続・音声・片付けを LiveView から移したもの。画面はこれだけを使う。
  - 状態：`phase: Phase`（connecting, live, reconnecting, timedOut）、`errorMessage: String?`、`offlineMessage: String?`、`videoTrack`、`videoRefreshID: Int`、`isCameraAudioEnabled`、`isSpeakerMuted`、`isMicActive`、`isAudioOnly`、`isPiPActive`、`isPiPAvailable`、`connectedUsers: [String]`、`photoResult: PhotoResult?`（saved, denied, failed）
  - 操作：`start() async`、`stop() async`、`retry()`、`setCameraAudio(_:) async`、`toggleSpeaker()`、`setMic(_ active: Bool)`、`setAudioOnly(_:)`、`savePhoto() async`、`togglePiP()`
- `CameraControlService.shared`：`func send(_ control: CameraControl, cameraId: String) async throws`、`func observe(cameraId:onChange:) -> ListenerRegistration`、`func clear(cameraId:) async throws`
- `CareEventService.shared`：`func add(kind:occurredAt:cameraId:) async throws`、`func observeLatest(cameraId:onChange: (CareEvent?) -> Void) -> ListenerRegistration`、`func fetch(cameraId:before: Date?, limit: Int) async throws -> [CareEvent]`（新しい順）
- `MonitorViewModel`：`latestEvents: [String: CareEvent]`、`records: [CareEvent]`、`hasMoreRecords`、`loadRecords() async`、`loadMoreRecords() async`（全カメラ分を新しい順にまとめる）、`soundAlertsEnabled: Bool`、`setSoundAlerts(_:) async`
- `CameraViewModel`：`soundAlertsEnabled`、`batteryAlertsEnabled`、`setSoundAlerts(_:) async`、`setBatteryAlerts(_:) async`、`soundscape`、`facing`、`isTorchOn`
- 画面の文字は、この段階の仕事では足さない。画面に出す文が要るときは enum などの状態で返す。
