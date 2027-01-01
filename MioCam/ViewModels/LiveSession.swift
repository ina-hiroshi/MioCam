import SwiftUI
import WebRTC
import FirebaseFirestore

@MainActor
final class LiveSession: ObservableObject {
    enum Phase { case connecting, live, reconnecting, timedOut }
    enum PhotoResult { case saved, denied, failed }

    private weak var viewModel: MonitorViewModel?
    private let cameraLink: MonitorLinkModel
    let pictureInPicture = PictureInPictureController()
    @Published private(set) var isAudioOnly = false
    @Published private(set) var isPiPActive = false
    @Published private(set) var isPiPAvailable = false
    @Published private(set) var photoResult: PhotoResult?

    var phase: Phase {
        if connectionTimedOut { return .timedOut }
        if isReconnecting { return .reconnecting }
        return isConnecting ? .connecting : .live
    }

    init(viewModel: MonitorViewModel, cameraLink: MonitorLinkModel) {
        self.viewModel = viewModel
        self.cameraLink = cameraLink
        pictureInPicture.onStateChange = { [weak self] active, available in
            self?.isPiPActive = active
            self?.isPiPAvailable = available
        }
    }

    func retry() {
        connectionTimedOut = false
        errorMessage = nil
        Task { [weak self] in
            guard let self, !hasCleanedUp else { return }
            await startConnection()
        }
    }

    func toggleSpeaker() {
        if isCameraAudioEnabled {
            isSpeakerMuted.toggle()
            audioTrack?.isEnabled = !isSpeakerMuted
        } else {
            Task { [weak self] in await self?.setCameraAudio(true) }
        }
    }

    func setMic(_ active: Bool) {
        if active { enableMic() } else { disableMic() }
    }

    func setAudioOnly(_ enabled: Bool) {
        isAudioOnly = enabled
        videoTrack?.isEnabled = !enabled
        pictureInPicture.setTrack(enabled ? nil : videoTrack)
        pictureInPicture.setEnabled(!enabled)
        UIApplication.shared.isIdleTimerDisabled = !enabled
        if enabled {
            isSpeakerMuted = false
            audioTrack?.isEnabled = isCameraAudioEnabled
            Task { [weak self] in
                guard let self, isAudioOnly else { return }
                await setCameraAudio(true)
            }
        } else {
            videoRefreshID += 1
        }
    }

    func savePhoto() async {
        guard !isAudioOnly, let videoTrack else {
            photoResult = .failed
            return
        }
        photoResult = await FrameCapturer.save(from: videoTrack)
    }

    func togglePiP() { pictureInPicture.toggle() }

    func cameraOnlineChanged(_ online: Bool?) {
        if online == false && hasEverConnected {
            offlineMessage = String(localized: "camera_went_offline")
        }
        guard online == true, !hasCleanedUp, let sessionId else { return }
        let action = LiveRecoveryPolicy.action(
            isOnline: true,
            isConnected: webRTCService.connectionState(for: sessionId) == .connected,
            isReconnectScheduled: reconnectTask != nil,
            hasOfflineMessage: offlineMessage != nil,
            hasStoppedRetrying: errorMessage != nil && !isConnecting && iceRestartTimeoutTask == nil
        )
        switch action {
        case .none:
            break
        case .clearOfflineMessage:
            offlineMessage = nil
        case .reconnect:
            let hasReturned = offlineMessage != nil
            offlineMessage = nil
            if hasReturned {
                reconnectAttempt = 0
            }
            // カメラは起動時に古いセッションを消すため、片付けが済むのを待つ
            scheduleFullReconnect(delay: hasReturned ? 3 : 0)
        }
    }

    func refreshVideo() {
        if videoTrack != nil { videoRefreshID += 1 }
    }

    @Published private(set) var isConnecting = true
    @Published private(set) var isReconnecting = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var videoTrack: RTCVideoTrack? {
        didSet { pictureInPicture.setTrack(isAudioOnly ? nil : videoTrack) }
    }
    private var audioTrack: RTCAudioTrack?
    private var sessionId: String?
    private var createdSessionId: String?
    private var pendingICECandidates: [(sessionId: String, candidate: RTCIceCandidate)] = []
    private var connectionCamera: CameraModel?
    private var displayNameTask: Task<String?, Never>?
    private var networkPathObserver: NetworkPathObserver?
    private var iceRestartSupported = false
    private var restartGeneration = 0
    private var receivedRestartAnswerGeneration: Int?
    private var isAwaitingRestartAnswer = false
    private var hasWrittenRestartOffer = false
    private var hasAttemptedIceRestart = false
    private var iceRestartTimeoutTask: Task<Void, Never>?
    private var sessionMonitorListener: ListenerRegistration?  // Answerと音声設定を統合
    private var iceCandidateListener: ListenerRegistration?
    private var originalIdleTimerDisabled: Bool = false
    @Published private(set) var isMicActive = false
    @Published private(set) var offlineMessage: String?
    @Published private(set) var isSpeakerMuted = false
    private var isAudioPermitted = false  // カメラ側の音声許可状態
    @Published private(set) var isCameraAudioEnabled = false  // セッション更新からのキャッシュ、getDocument回避用
    private var connectionTimeoutTask: Task<Void, Never>?
    @Published private(set) var connectionTimedOut = false
    private var reconnectAttempt = 0
    private var reconnectTask: Task<Void, Never>?
    @Published private(set) var hasEverConnected = false  // 一度でも接続に成功したか
    private var hasReceivedAnswer = false  // Answerを既に受信・設定済みか
    @Published private(set) var connectedUsers: [String] = []  // 接続中のユーザー名リスト
    private var connectedSessionsListener: ListenerRegistration?
    private var userDisplayNameCache: [String: String] = [:]  // ユーザーID -> displayNameのキャッシュ
    private var hasCleanedUp = false  // 二重クリーンアップ防止
    private var networkChangeReconnectScheduled = false  // ネットワーク変化による再接続の重複防止
    @Published private(set) var videoRefreshID = 0  // トラック再アタッチ用（ビュー破棄なし）
    private var engagementCountedSessionIds: Set<String> = []
    
    private let maxReconnectAttempts = 5
    private let connectionTimeoutNanoseconds: UInt64 = 30_000_000_000
    
    private let webRTCService = WebRTCService.shared
    private let signalingService = SignalingService.shared
    private let backgroundAudioService = BackgroundAudioService.shared
    
    // WebRTCServiceDelegate用のヘルパー
    private class WebRTCDelegate: NSObject, WebRTCServiceDelegate {
        var onStateChange: ((WebRTCConnectionState, String) -> Void)?
        var onRemoteVideoTrack: ((RTCVideoTrack, String) -> Void)?
        var onRemoteAudioTrack: ((RTCAudioTrack) -> Void)?
        var onICECandidate: ((RTCIceCandidate, String) async -> Void)?
        var onOfferGenerated: ((RTCSessionDescription, String) async -> Void)?
        
        nonisolated func webRTCService(_ service: WebRTCService, didChangeState state: WebRTCConnectionState, for sessionId: String) {
            Task { @MainActor in
                onStateChange?(state, sessionId)
            }
        }
        
        nonisolated func webRTCService(_ service: WebRTCService, didReceiveRemoteVideoTrack track: RTCVideoTrack, for sessionId: String) {
            Task { @MainActor in
                onRemoteVideoTrack?(track, sessionId)
            }
        }
        
        nonisolated func webRTCService(_ service: WebRTCService, didReceiveRemoteAudioTrack track: RTCAudioTrack, for sessionId: String) {
            Task { @MainActor in
                onRemoteAudioTrack?(track)
            }
        }
        
        nonisolated func webRTCService(_ service: WebRTCService, didGenerateICECandidate candidate: RTCIceCandidate, for sessionId: String) {
            Task { @MainActor in
                await onICECandidate?(candidate, sessionId)
            }
        }
        
        nonisolated func webRTCService(_ service: WebRTCService, didGenerateAnswer sdp: RTCSessionDescription, for sessionId: String) {
            // モニター側では使用しない
        }
        
        nonisolated func webRTCService(_ service: WebRTCService, didGenerateOffer sdp: RTCSessionDescription, for sessionId: String) {
            Task { @MainActor in
                await onOfferGenerated?(sdp, sessionId)
            }
        }
    }
    
    private var webRTCDelegate: WebRTCDelegate?
    
    func start() async {
        guard networkPathObserver == nil, !Task.isCancelled else { return }
        WidgetSync.shared.cameraViewed(cameraLink.cameraId)
        let pathObserver = NetworkPathObserver { [weak self] in
            self?.handleNetworkPathChange()
        }
        networkPathObserver = pathObserver
        pathObserver.start()

        // アイドルタイマーを無効化（画面スリープを防止）
        originalIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        
        // WebRTCデリゲートを設定
        let delegate = WebRTCDelegate()
        delegate.onStateChange = { [weak self] state, sessionId in
            self?.handleConnectionStateChange(state, sessionId: sessionId)
        }
        delegate.onRemoteVideoTrack = { [weak self] track, incomingSessionId in
            self?.handleRemoteVideoTrack(track, incomingSessionId: incomingSessionId)
        }
        delegate.onRemoteAudioTrack = { [weak self] track in
            self?.handleRemoteAudioTrack(track)
        }
        delegate.onICECandidate = { [weak self] candidate, sessionId in
            await self?.handleICECandidate(candidate, sessionId: sessionId)
        }
        delegate.onOfferGenerated = { [weak self] offer, sessionId in
            await self?.handleOfferGenerated(offer, sessionId: sessionId)
        }
        webRTCDelegate = delegate
        webRTCService.delegate = delegate
        
        // モニター側のAVAudioSession設定
        backgroundAudioService.startForMonitorMode()
        
        await startConnection()
    }

    private func startConnection() async {
        guard let user = AuthenticationService.shared.currentUser else {
            errorMessage = String(localized: "auth_required")
            isConnecting = false
            return
        }

        // 古いセッションのコールバックを無効にしてから接続を作り直す
        let oldSessionId = sessionId
        let newSessionId = UUID().uuidString
        sessionId = newSessionId
        hasCleanedUp = false
        createdSessionId = nil
        pendingICECandidates.removeAll()
        connectionCamera = nil
        iceRestartSupported = false
        resetIceRestart()
        reconnectTask?.cancel()
        reconnectTask = nil
        networkChangeReconnectScheduled = false
        displayNameTask?.cancel()

        let monitorUserId = user.uid
        let authDisplayName = user.displayName
        displayNameTask = Task {
            if let authDisplayName, !authDisplayName.isEmpty {
                return authDisplayName
            }
            do {
                let userDoc = try await FirestoreService.shared.db
                    .collection("users")
                    .document(monitorUserId)
                    .getDocument()
                if let name = userDoc.data()?["displayName"] as? String, !name.isEmpty {
                    return name
                }
            } catch {
                print("ユーザー情報取得エラー: \(error.localizedDescription)")
            }
            return nil
        }

        if let oldSessionId {
            sessionMonitorListener?.remove()
            sessionMonitorListener = nil
            iceCandidateListener?.remove()
            iceCandidateListener = nil
            connectedSessionsListener?.remove()
            connectedSessionsListener = nil
            webRTCService.closeSession(sessionId: oldSessionId)
            videoTrack = nil
            audioTrack = nil
            // 古いセッションの削除が新しい接続を待たせないようにする
            Task { [signalingService, cameraLink] in
                try? await signalingService.updateSessionStatus(
                    cameraId: cameraLink.cameraId, sessionId: oldSessionId, status: .disconnected
                )
                try? await signalingService.deleteSession(
                    cameraId: cameraLink.cameraId, sessionId: oldSessionId
                )
            }
        }

        isConnecting = true
        errorMessage = nil
        connectionTimedOut = false
        hasReceivedAnswer = false
        
        // 既存のタイムアウトタスクをキャンセル
        connectionTimeoutTask?.cancel()
        
        // 30秒のタイムアウトタスクを開始
        connectionTimeoutTask = Task { @MainActor [weak self, connectionTimeoutNanoseconds] in
            try? await Task.sleep(nanoseconds: connectionTimeoutNanoseconds)
            guard let self else { return }
            guard !Task.isCancelled, sessionId == newSessionId, isConnecting, videoTrack == nil else { return }
            if reconnectAttempt >= maxReconnectAttempts {
                connectionTimedOut = true
                errorMessage = String(localized: "connection_timing_out")
            }
            scheduleReconnectAfterFailure()
        }
        
        do {
            // カメラ情報を取得（MonitorViewModelのcameraStatusesを優先、未ロード時のみFirestoreから取得）
            var camera = viewModel?.cameraStatuses[cameraLink.cameraId]
            if camera == nil {
                camera = try await CameraFirestoreService.shared.getCamera(cameraId: cameraLink.cameraId)
            }
            guard sessionId == newSessionId, !hasCleanedUp else { return }
            guard let camera = camera else {
                errorMessage = String(localized: "camera_not_found")
                isConnecting = false
                return
            }
            
            // カメラがオフラインの場合は接続を試みない
            guard camera.isOnline else {
                errorMessage = String(localized: "camera_offline")
                isConnecting = false
                isReconnecting = false
                offlineMessage = String(localized: "camera_offline")
                return
            }
            offlineMessage = nil
            
            connectionCamera = camera
            
            // 1. WebRTC接続を開始してOfferを生成
            // Offerはdelegate経由で受け取る（handleOfferGenerated）
            try await webRTCService.startConnection(sessionId: newSessionId)
            
            // 接続済みセッションを監視（接続中のユーザー名を取得）
            // 接続確立後に開始（handleRemoteVideoTrackで開始）
            
        } catch {
            guard sessionId == newSessionId, !hasCleanedUp else { return }
            errorMessage = error.localizedDescription
            isConnecting = false
        }
    }
    
    // MARK: - Connected Sessions Observation
    
    /// 接続済みセッションを監視して接続中のユーザー名を取得
    private func startObservingConnectedSessions(cameraId: String, currentSessionId: String?) {
        // 既存のリスナーを削除
        connectedSessionsListener?.remove()
        connectedSessionsListener = nil
        
        connectedSessionsListener = signalingService.observeConnectedSessions(cameraId: cameraId) { [weak self] result in
            Task { @MainActor in
                guard let self, !self.hasCleanedUp, self.sessionId == currentSessionId else { return }
                switch result {
                case .success(let sessions):
                    // 接続中のユーザーのdisplayNameを取得（自分のセッションも含む）
                    // monitorUserIdで重複を排除（同じユーザーは1回だけ表示）
                    var userNames: [String] = []
                    var seenUserIds: Set<String> = []
                    
                    #if DEBUG
                    print("接続済みセッション数: \(sessions.count)")
                    #endif
                    
                    // フィルタリング: 重複ユーザーIDを排除（自分のセッションも含める）
                    var targetSessions: [SessionModel] = []
                    for session in sessions {
                        // 同じユーザーIDのセッションは1回だけ表示（重複排除）
                        if seenUserIds.contains(session.monitorUserId) {
                            #if DEBUG
                            print("重複ユーザーをスキップ: \(session.monitorUserId)")
                            #endif
                            continue
                        }
                        seenUserIds.insert(session.monitorUserId)
                        targetSessions.append(session)
                    }
                    
                    #if DEBUG
                    print("フィルタリング後のセッション数: \(targetSessions.count)")
                    #endif
                    
                    // session.displayName を優先し、キャッシュ、monitorDeviceName の順で使用（users read 削減）
                    for session in targetSessions {
                        let displayName: String
                        if let name = session.displayName, !name.isEmpty {
                            displayName = name
                            self.userDisplayNameCache[session.monitorUserId] = name
                        } else if let cached = self.userDisplayNameCache[session.monitorUserId], !cached.isEmpty {
                            displayName = cached
                        } else {
                            displayName = session.monitorDeviceName
                        }
                        if !displayName.isEmpty {
                            userNames.append(displayName)
                        }
                    }
                    
                    #if DEBUG
                    print("表示するユーザー名: \(userNames)")
                    #endif
                    
                    // 実際に変更があった場合のみ更新（不要な再描画を防止）
                    if self.connectedUsers != userNames {
                        self.connectedUsers = userNames
                    }
                    
                case .failure(let error):
                    print("接続済みセッション監視エラー: \(error.localizedDescription)")
                }
            }
        }
    }
    
    // MARK: - WebRTC Delegate Handlers
    
    func handleOfferGenerated(_ offer: RTCSessionDescription, sessionId: String) async {
        guard let monitorUserId = AuthenticationService.shared.currentUser?.uid else {
            errorMessage = String(localized: "auth_required")
            isConnecting = false
            return
        }
        
        // セッションIDが一致しているか確認
        guard sessionId == self.sessionId, !hasCleanedUp else {
            return
        }
        
        // 接続開始時に取得したカメラ情報を使う
        var camera = connectionCamera
        if camera == nil {
            do {
                camera = try await CameraFirestoreService.shared.getCamera(cameraId: cameraLink.cameraId)
            } catch {
                errorMessage = String(format: String(localized: "camera_info_fetch_failed"), error.localizedDescription)
                isConnecting = false
                return
            }
        }
        
        guard let camera = camera else {
            errorMessage = String(localized: "camera_info_unavailable")
            isConnecting = false
            return
        }
        
        do {
            // デバイス情報を取得
            let monitorDeviceId = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
            let monitorDeviceName = UIDevice.current.name
            
            // 2. Firestoreにセッション + Offerを書き込み（UUIDをドキュメントIDとして使用）
            let displayName = await displayNameTask?.value
            guard sessionId == self.sessionId, !hasCleanedUp else { return }

            #if DEBUG
            print("セッション作成時のdisplayName: \(displayName ?? "nil")")
            #endif
            
            // セッションを作成
            _ = try await signalingService.createSession(
                cameraId: cameraLink.cameraId,
                sessionId: sessionId,
                monitorUserId: monitorUserId,
                monitorDeviceId: monitorDeviceId,
                monitorDeviceName: monitorDeviceName,
                pairingCode: camera.pairingCode,
                offer: offer.toDict(),
                displayName: displayName
            )
            
            guard sessionId == self.sessionId, !hasCleanedUp else {
                try? await signalingService.deleteSession(cameraId: cameraLink.cameraId, sessionId: sessionId)
                return
            }
            createdSessionId = sessionId
            let candidates = pendingICECandidates.filter { $0.sessionId == sessionId }
            pendingICECandidates.removeAll()

            // 3. セッション監視（Answer・音声設定を1リスナーで取得、DB読み取り削減）
            sessionMonitorListener = signalingService.observeSessionForMonitor(
                cameraId: cameraLink.cameraId,
                sessionId: sessionId,
                onAnswer: { [weak self] result in
                    Task { @MainActor in
                        await self?.handleAnswerReceived(result, sessionId: sessionId)
                    }
                },
                onSessionUpdate: { [weak self] result in
                    Task { @MainActor in
                        await self?.handleSessionUpdate(result, sessionId: sessionId)
                    }
                }
            )
            
            // 4. ICE Candidatesを監視（カメラ側から）
            iceCandidateListener = signalingService.observeICECandidates(
                cameraId: cameraLink.cameraId,
                sessionId: sessionId
            ) { [weak self] result in
                Task { @MainActor in
                    await self?.handleICECandidatesReceived(result, sessionId: sessionId)
                }
            }
            
            for entry in candidates {
                await handleICECandidate(entry.candidate, sessionId: sessionId)
            }
        } catch {
            guard sessionId == self.sessionId, !hasCleanedUp else { return }
            errorMessage = error.localizedDescription
            isConnecting = false
        }
    }
    
    func handleAnswerReceived(_ result: Result<[String: Any]?, Error>, sessionId: String) async {
        guard !hasCleanedUp else { return }
        // セッションIDが一致しているか確認
        guard sessionId == self.sessionId else {
            #if DEBUG
            print("handleAnswerReceived: セッションID不一致 (expected: \(self.sessionId ?? "nil"), received: \(sessionId))")
            #endif
            return
        }
        
        // 既にAnswerを設定済みの場合はスキップ（重複処理防止）
        guard !hasReceivedAnswer else {
            #if DEBUG
            print("handleAnswerReceived: 既にAnswerを設定済みのためスキップ")
            #endif
            return
        }
        
        switch result {
        case .success(let answerDict):
            guard let answerDict = answerDict,
                  let answer = RTCSessionDescription.from(dict: answerDict) else {
                // Answerがまだない場合は待機
                #if DEBUG
                print("handleAnswerReceived: Answerがまだありません")
                #endif
                return
            }
            
            // フラグを先に立てて重複呼び出しを防止
            hasReceivedAnswer = true
            
            #if DEBUG
            print("handleAnswerReceived: Answerを受信しました")
            #endif
            
            do {
                // 5. Answerを設定
                try await webRTCService.handleAnswer(sessionId: sessionId, answer: answer)
                #if DEBUG
                print("handleAnswerReceived: Answerを設定しました")
                #endif
            } catch {
                // エラー時はフラグをリセットして再試行可能にする
                hasReceivedAnswer = false
                errorMessage = String(format: String(localized: "answer_set_failed"), error.localizedDescription)
                isConnecting = false
                #if DEBUG
                print("handleAnswerReceived: Answer設定エラー - \(error.localizedDescription)")
                #endif
            }
            
        case .failure(let error):
            errorMessage = String(format: String(localized: "answer_receive_failed"), error.localizedDescription)
            isConnecting = false
            #if DEBUG
            print("handleAnswerReceived: Answer受信エラー - \(error.localizedDescription)")
            if error.localizedDescription.contains("Network connectivity") || error.localizedDescription.contains("Unavailable") {
                print("VideoDebug: Firestore ネットワーク変化検知 (Answer) - DecompressionSessionRemote エラーとの相関用")
            }
            #endif
            if isFirestoreNetworkError(error) && hasEverConnected {
                scheduleReconnectForNetworkChange()
            }
        }
    }
    
    @MainActor
    func handleICECandidatesReceived(_ result: Result<[ICECandidateModel], Error>, sessionId: String) async {
        guard !hasCleanedUp, sessionId == self.sessionId else { return }
        switch result {
        case .success(let candidates):
            let cameraCandidates = candidates.filter { $0.sender == .camera }
            #if DEBUG
            print("Monitor: カメラICE候補受信 - カメラ側:\(cameraCandidates.count)件")
            for c in cameraCandidates {
                print("Monitor: 候補内容 - \(String(c.candidate.prefix(120)))")
            }
            #endif
            
            for candidateModel in cameraCandidates {
                guard let iceCandidate = RTCIceCandidate.from(dict: [
                    "candidate": candidateModel.candidate,
                    "sdpMid": candidateModel.sdpMid as Any,
                    "sdpMLineIndex": candidateModel.sdpMLineIndex ?? 0
                ]) else {
                    continue
                }
                
                // 同期版addICECandidate（async/awaitデッドロック回避）
                webRTCService.addICECandidate(sessionId: sessionId, candidate: iceCandidate)
            }
            
        case .failure(let error):
            print("ICE Candidate監視エラー: \(error.localizedDescription)")
            #if DEBUG
            if error.localizedDescription.contains("Network connectivity") || error.localizedDescription.contains("Unavailable") {
                print("VideoDebug: Firestore ネットワーク変化検知 (ICE) - DecompressionSessionRemote エラーとの相関用")
            }
            #endif
            if isFirestoreNetworkError(error) && hasEverConnected {
                scheduleReconnectForNetworkChange()
            }
        }
    }
    
    func handleSessionUpdate(_ result: Result<[String: Any]?, Error>, sessionId: String) async {
        guard !hasCleanedUp, sessionId == self.sessionId else { return }
        switch result {
        case .success(let sessionData):
            guard let sessionData else {
                if hasReceivedAnswer && reconnectTask == nil {
                    scheduleFullReconnect()
                }
                return
            }
            iceRestartSupported = sessionData["iceRestartSupported"] as? Bool ?? false
            
            // isAudioEnabledがnilの場合はfalseとして扱う（デフォルトOFF）
            let isAudioEnabled = sessionData["isAudioEnabled"] as? Bool ?? false
            isCameraAudioEnabled = isAudioEnabled
            
            // カメラ音声の有効状態を更新
            isAudioPermitted = isAudioEnabled
            
            // オーディオトラックが既にあれば設定を適用（なければhandleRemoteAudioTrackで適用）
            if let track = audioTrack {
                track.isEnabled = isAudioEnabled && !isSpeakerMuted
            }
            
            if isAwaitingRestartAnswer,
               let generation = sessionData["restartAnswerGeneration"] as? Int,
               generation == restartGeneration, generation != receivedRestartAnswerGeneration,
               let answerData = sessionData["restartAnswer"] as? [String: Any],
               let answer = RTCSessionDescription.from(dict: answerData), answer.type == .answer {
                receivedRestartAnswerGeneration = generation
                do {
                    try await webRTCService.handleRestartAnswer(sessionId: sessionId, answer: answer)
                    guard self.sessionId == sessionId, !hasCleanedUp, iceRestartTimeoutTask != nil else { return }
                    isAwaitingRestartAnswer = false
                    if webRTCService.connectionState(for: sessionId) == .connected {
                        handleConnectionStateChange(.connected, sessionId: sessionId)
                    }
                } catch {
                    print("ICE再起動のAnswer設定エラー: \(error.localizedDescription)")
                }
            }

        case .failure(let error):
            print("セッション監視エラー: \(error.localizedDescription)")
            #if DEBUG
            if error.localizedDescription.contains("Network connectivity") || error.localizedDescription.contains("Unavailable") {
                print("VideoDebug: Firestore ネットワーク変化検知 (SessionUpdate) - DecompressionSessionRemote エラーとの相関用")
            }
            #endif
            if isFirestoreNetworkError(error) && hasEverConnected {
                scheduleReconnectForNetworkChange()
            }
        }
    }
    
    /// Firestoreの「Network connectivity changed」等のネットワークエラーかどうか
    private func isFirestoreNetworkError(_ error: Error) -> Bool {
        let desc = error.localizedDescription
        return desc.contains("Network connectivity") || desc.contains("Unavailable")
    }
    
    private func handleNetworkPathChange() {
        guard hasEverConnected, sessionId != nil, !hasCleanedUp else { return }
        if iceRestartSupported {
            performIceRestart()
        } else {
            scheduleReconnectForNetworkChange()
        }
    }

    /// リスナーが止まった場合はセッションごと作り直す
    private func scheduleReconnectForNetworkChange() {
        guard !networkChangeReconnectScheduled else { return }
        networkChangeReconnectScheduled = true
        reconnectAttempt = 0
        scheduleFullReconnect(delay: 3)
    }

    private func scheduleFullReconnect(delay: Double = 0) {
        resetIceRestart()
        isReconnecting = true
        isConnecting = false
        errorMessage = nil
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil

        reconnectTask?.cancel()
        reconnectTask = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard let self, !Task.isCancelled, !hasCleanedUp else { return }
            reconnectTask = nil
            await startConnection()
        }
    }

    private func scheduleReconnectAfterFailure(immediately: Bool = false) {
        if reconnectAttempt < maxReconnectAttempts {
            let delay = immediately ? 0 : pow(2.0, Double(reconnectAttempt)) // 1秒、2秒、4秒、8秒、16秒
            reconnectAttempt += 1
            print("WebRTC: 再接続試行 \(reconnectAttempt)/\(maxReconnectAttempts) (\(Int(delay))秒後)")
            scheduleFullReconnect(delay: delay)
        } else {
            resetIceRestart()
            isConnecting = false
            isReconnecting = false
            if errorMessage == nil {
                errorMessage = hasEverConnected ? String(localized: "connection_lost_reconnect_failed") : String(localized: "connection_lost")
            }
        }
    }

    private func performIceRestart() {
        guard let sessionId, hasReceivedAnswer, !hasCleanedUp,
              !hasAttemptedIceRestart, reconnectTask == nil else { return }
        hasAttemptedIceRestart = true
        isAwaitingRestartAnswer = true
        hasWrittenRestartOffer = false
        isReconnecting = true
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil

        restartGeneration += 1
        let generation = restartGeneration
        iceRestartTimeoutTask = Task { @MainActor [weak self, connectionTimeoutNanoseconds] in
            try? await Task.sleep(nanoseconds: connectionTimeoutNanoseconds)
            guard let self else { return }
            guard !Task.isCancelled, !hasCleanedUp, self.sessionId == sessionId else { return }
            scheduleReconnectAfterFailure(immediately: true)
        }

        Task { @MainActor [weak self, webRTCService] in
            do {
                let offer = try await webRTCService.restartIce(sessionId: sessionId)
                guard let self, !hasCleanedUp, self.sessionId == sessionId,
                      restartGeneration == generation, iceRestartTimeoutTask != nil else { return }
                try await signalingService.setRestartOffer(
                    cameraId: cameraLink.cameraId, sessionId: sessionId, offer: offer.toDict(), generation: generation
                )
                guard !hasCleanedUp, self.sessionId == sessionId,
                      restartGeneration == generation, reconnectTask == nil else { return }
                hasWrittenRestartOffer = true
                let candidates = pendingICECandidates.filter { $0.sessionId == sessionId }
                pendingICECandidates.removeAll { $0.sessionId == sessionId }
                for entry in candidates {
                    await handleICECandidate(entry.candidate, sessionId: sessionId)
                }
            } catch {
                print("ICE再起動のOffer送信エラー: \(error.localizedDescription)")
                guard let self, !hasCleanedUp, self.sessionId == sessionId,
                      restartGeneration == generation, iceRestartTimeoutTask != nil else { return }
                scheduleReconnectAfterFailure()
            }
        }
    }

    private func resetIceRestart() {
        iceRestartTimeoutTask?.cancel()
        iceRestartTimeoutTask = nil
        isAwaitingRestartAnswer = false
        hasWrittenRestartOffer = false
        hasAttemptedIceRestart = false
        receivedRestartAnswerGeneration = nil
    }

    func handleICECandidate(_ candidate: RTCIceCandidate, sessionId: String) async {
        // モニター側で生成されたICE CandidateをFirestoreに書き込み
        guard sessionId == self.sessionId, !hasCleanedUp, AuthenticationService.shared.currentUser?.uid != nil else { return }
        guard createdSessionId == sessionId,
              !isAwaitingRestartAnswer || hasWrittenRestartOffer else {
            pendingICECandidates.append((sessionId, candidate))
            return
        }
        
        do {
            try await signalingService.addICECandidate(
                cameraId: cameraLink.cameraId,
                sessionId: sessionId,
                candidate: candidate.sdp,
                sdpMid: candidate.sdpMid,
                sdpMLineIndex: candidate.sdpMLineIndex,
                sender: .monitor
            )
        } catch {
            print("ICE Candidate送信エラー: \(error.localizedDescription)")
        }
    }
    
    func handleRemoteVideoTrack(_ track: RTCVideoTrack, incomingSessionId: String) {
        // セッションIDが一致しているか確認（再接続・複数セッション時の誤表示防止）
        guard incomingSessionId == sessionId else {
            #if DEBUG
            print("handleRemoteVideoTrack: セッションID不一致のためスキップ (expected: \(sessionId ?? "nil"), received: \(incomingSessionId))")
            #endif
            return
        }
        
        #if DEBUG
        print("handleRemoteVideoTrack: リモートビデオトラックを受信しました")
        #endif
        
        // リモートビデオトラックを受信（refreshToken でトラック再アタッチ、ビュー破棄なし）
        track.isEnabled = !isAudioOnly
        videoTrack = track
        videoRefreshID += 1
        isConnecting = false
        errorMessage = nil
        connectionTimedOut = false
        // タイムアウトタスクをキャンセル
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        
        // 接続確立後に接続済みセッションの監視を開始
        if connectedSessionsListener == nil, let sessionId = sessionId {
            #if DEBUG
            print("handleRemoteVideoTrack: 接続済みセッションの監視を開始します")
            #endif
            startObservingConnectedSessions(cameraId: cameraLink.cameraId, currentSessionId: sessionId)
        }
        
        if isAudioOnly && !isCameraAudioEnabled {
            Task { [weak self] in
                guard let self, isAudioOnly, !hasCleanedUp, sessionId == incomingSessionId else { return }
                await setCameraAudio(true)
            }
        }

        if !engagementCountedSessionIds.contains(incomingSessionId) {
            engagementCountedSessionIds.insert(incomingSessionId)
            UserEngagementStore.shared.registerSuccessfulConnectionEvent()
        }
    }
    
    func handleRemoteAudioTrack(_ track: RTCAudioTrack) {
        // リモートオーディオトラックを受信（カメラ側からの音声）
        audioTrack = track
        
        // セッション監視からのキャッシュ値を使用（getDocumentを回避してDB読み取り削減）
        let isAudioEnabled = isCameraAudioEnabled
        isAudioPermitted = isAudioEnabled
        track.isEnabled = isAudioEnabled && !isSpeakerMuted
        
        // WebRTCがオーディオルートを変更している可能性があるため、スピーカー出力を強制
        backgroundAudioService.ensureSpeakerOutput()
    }
    
    // MARK: - Push-to-Talk
    
    func setCameraAudio(_ enabled: Bool) async {
        guard let sessionId = sessionId else { return }
        do {
            try await signalingService.updateAudioEnabled(
                cameraId: cameraLink.cameraId,
                sessionId: sessionId,
                enabled: enabled
            )
            guard self.sessionId == sessionId, !hasCleanedUp else { return }
            isCameraAudioEnabled = enabled
            isAudioPermitted = enabled
            if enabled {
                isSpeakerMuted = false
                audioTrack?.isEnabled = true
            } else {
                audioTrack?.isEnabled = false
            }
        } catch {
            print("音声設定の更新に失敗しました: \(error.localizedDescription)")
        }
    }
    
    private func enableMic() {
        guard let sessionId = sessionId else { return }
        isMicActive = true
        webRTCService.setMonitorMicEnabled(sessionId: sessionId, enabled: true)
    }
    
    private func disableMic() {
        guard let sessionId = sessionId else { return }
        isMicActive = false
        webRTCService.setMonitorMicEnabled(sessionId: sessionId, enabled: false)
    }
    
    func handleConnectionStateChange(_ state: WebRTCConnectionState, sessionId: String) {
        // セッションIDが一致しているか確認
        guard sessionId == self.sessionId, !hasCleanedUp else {
            return
        }
        
        switch state {
        case .connected:
            guard !isAwaitingRestartAnswer, reconnectTask == nil else { return }
            resetIceRestart()
            // ICE再起動では既存の映像トラックを使う
            if videoTrack != nil {
                isConnecting = false
            }
            isReconnecting = false
            errorMessage = nil
            connectionTimedOut = false
            hasEverConnected = true
            reconnectAttempt = 0
            // タイムアウトタスクをキャンセル
            connectionTimeoutTask?.cancel()
            connectionTimeoutTask = nil
            
            // WebRTC接続完了後にスピーカー出力を確実にする
            backgroundAudioService.ensureSpeakerOutput()
            // 接続確立後に接続済みセッションの監視を開始（まだ開始されていない場合）
            if connectedSessionsListener == nil, let currentSessionId = self.sessionId {
                startObservingConnectedSessions(cameraId: cameraLink.cameraId, currentSessionId: currentSessionId)
            }
        case .disconnected:
            isReconnecting = true
        case .failed:
            guard reconnectTask == nil else { return }
            connectionTimeoutTask?.cancel()
            connectionTimeoutTask = nil

            if iceRestartSupported && hasReceivedAnswer && !hasAttemptedIceRestart {
                performIceRestart()
            } else {
                scheduleReconnectAfterFailure()
            }
        case .closed:
            // 再接続中でない場合のみ状態をリセット
            if reconnectTask == nil {
                isConnecting = false
                isReconnecting = false
            }
            connectionTimeoutTask?.cancel()
            connectionTimeoutTask = nil
        case .connecting:
            isConnecting = true
        case .new:
            break
        }
    }
    
    @MainActor
    func stop() async {
        // 二重実行防止（MainActor上で排他制御して競合を防ぐ）
        guard !hasCleanedUp else { return }
        hasCleanedUp = true
        pictureInPicture.stop()
        networkPathObserver?.stop()
        networkPathObserver = nil
        createdSessionId = nil
        pendingICECandidates.removeAll()
        connectionCamera = nil
        displayNameTask?.cancel()
        displayNameTask = nil
        iceRestartSupported = false
        resetIceRestart()
        
        // すべてのタスクをキャンセル
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        networkChangeReconnectScheduled = false
        
        // マイクを無効化
        if isMicActive {
            disableMic()
        }
        
        // リスナーを削除
        sessionMonitorListener?.remove()
        sessionMonitorListener = nil
        iceCandidateListener?.remove()
        iceCandidateListener = nil
        connectedSessionsListener?.remove()
        connectedSessionsListener = nil
        
        // WebRTCセッションを終了
        let sessionIdToCleanup = sessionId
        if let sid = sessionIdToCleanup {
            webRTCService.closeSession(sessionId: sid)
            
            // Firestoreのセッションを確実に更新・削除（個別に try? で実行し、updateStatus 失敗時も deleteSession を確実に実行）
            try? await signalingService.updateSessionStatus(
                cameraId: cameraLink.cameraId,
                sessionId: sid,
                status: .disconnected
            )
            try? await signalingService.deleteSession(cameraId: cameraLink.cameraId, sessionId: sid)
        }
        
        webRTCService.delegate = nil
        webRTCDelegate = nil
        
        // セッションIDをnilに設定して再使用を防止
        sessionId = nil
        
        // 状態をリセット
        isConnecting = false
        isReconnecting = false
        hasEverConnected = false
        hasReceivedAnswer = false
        reconnectAttempt = 0
        errorMessage = nil
        connectionTimedOut = false
        videoTrack = nil
        audioTrack = nil
        connectedUsers = []
        userDisplayNameCache.removeAll()  // キャッシュをクリア
        
        // モニター側のAVAudioSession設定を解除
        backgroundAudioService.stopForMonitorMode()
        
        // アイドルタイマーを元に戻す
        UIApplication.shared.isIdleTimerDisabled = originalIdleTimerDisabled
    }
}
