//
//  NetworkPathObserver.swift
//  MioCam
//

import Network

/// 接続の種類が変わったか、切れた通信が戻ったかを判定する
struct NetworkPathChangeDetector {
    private var previousInterfaces: Set<NWInterface.InterfaceType>?
    private var wasDisconnected: Bool = false

    mutating func update(isSatisfied: Bool, interfaces: Set<NWInterface.InterfaceType>) -> Bool {
        if !isSatisfied {
            if previousInterfaces != nil {
                wasDisconnected = true
            }
            return false
        }

        if wasDisconnected {
            wasDisconnected = false
            previousInterfaces = interfaces
            return true
        }

        defer { previousInterfaces = interfaces }
        guard let previousInterfaces else { return false }
        return previousInterfaces != interfaces
    }
}

final class NetworkPathObserver {
    private let onChange: () -> Void
    private var monitor: NWPathMonitor?
    private var detector = NetworkPathChangeDetector()

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    func start() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
            guard let self, let monitor, self.monitor === monitor else { return }
            let interfaces = Set(path.availableInterfaces.map(\.type).filter { path.usesInterfaceType($0) })
            if self.detector.update(isSatisfied: path.status == .satisfied, interfaces: interfaces) {
                self.onChange()
            }
        }
        monitor.start(queue: .main)
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        detector = NetworkPathChangeDetector()
    }
}
