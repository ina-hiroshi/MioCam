import SwiftUI

struct PairedMonitorsView: View {
    @ObservedObject var viewModel: CameraViewModel
    var onShowQRCode: (() -> Void)? = nil

    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var revokeError: String?
    @State private var pendingMonitor: PairedMonitor?
    @State private var showConfirmation = false
    @State private var revokingId: String?

    var body: some View {
        List {
            Group {
                Section {
                    people
                }
                if let onShowQRCode {
                    Section {
                        Button(action: onShowQRCode) {
                            Label(String(localized: "add_person", table: "Camera"), systemImage: "qrcode")
                                .frame(minHeight: 44)
                        }
                        .disabled(viewModel.pairingCode == nil)
                    }
                }
            }
            .listRowBackground(Color.mioSecondaryBg)
        }
        .foregroundStyle(Color.mioTextPrimary)
        .scrollContentBackground(.hidden)
        .background(Color.mioPrimary)
        .navigationTitle(String(localized: "people", table: "Camera"))
        .task { await load() }
        .confirmationDialog(
            String(format: String(localized: "paired_monitors_revoke_title"), name(for: pendingMonitor)),
            isPresented: $showConfirmation,
            titleVisibility: .visible,
            presenting: pendingMonitor
        ) { monitor in
            Button(String(localized: "revoke", table: "Camera"), role: .destructive) {
                Task { await revoke(monitor) }
            }
            Button(String(localized: "cancel"), role: .cancel) {}
        } message: { _ in
            Text(String(localized: "paired_monitors_revoke_message"))
        }
        .alert(String(localized: "error"), isPresented: Binding(
            get: { revokeError != nil },
            set: { if !$0 { revokeError = nil } }
        )) {
            Button("OK") { revokeError = nil }
        } message: {
            Text(revokeError ?? "")
        }
    }

    @ViewBuilder
    private var people: some View {
        if isLoading {
            ProgressView()
        } else if loadFailed {
            Text(String(localized: "paired_monitors_load_failed"))
            Button {
                Task { await load() }
            } label: {
                Text(String(localized: "retry")).frame(minWidth: 44, minHeight: 44)
            }
        } else if viewModel.pairedMonitors.isEmpty {
            Text(String(localized: "paired_monitors_empty"))
        } else {
            ForEach(viewModel.pairedMonitors) { monitor in
                row(for: monitor)
            }
        }
    }

    private func row(for monitor: PairedMonitor) -> some View {
        PairedPersonRow(name: name(for: monitor), detail: detail(for: monitor)) {
            revokeButton(for: monitor)
        }
        .swipeActions(allowsFullSwipe: false) {
            Button(role: .destructive) {
                confirm(monitor)
            } label: {
                Text(String(localized: "revoke", table: "Camera"))
            }
            .disabled(revokingId != nil)
        }
    }

    private func detail(for monitor: PairedMonitor) -> String? {
        let devices = viewModel.connectedMonitors.filter { $0.monitorUserId == monitor.id }
        if !devices.isEmpty {
            return ([String(localized: "paired_monitors_connected")] + devices.map(\.deviceName)).joined(separator: " · ")
        }
        return monitor.pairedAt.map {
            String(format: String(localized: "paired_on", table: "Camera"), $0.formatted(.dateTime.month().day()))
        }
    }

    @ViewBuilder
    private func revokeButton(for monitor: PairedMonitor) -> some View {
        if revokingId == monitor.id {
            ProgressView()
        } else {
            Button(role: .destructive) {
                confirm(monitor)
            } label: {
                RevokePersonLabel()
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(String(format: String(localized: "revoke_person", table: "Camera"), name(for: monitor)))
            .disabled(revokingId != nil)
        }
    }

    private func name(for monitor: PairedMonitor?) -> String {
        if let name = monitor?.displayName, !name.isEmpty { return name }
        return String(localized: "anonymous_user")
    }

    private func confirm(_ monitor: PairedMonitor) {
        guard revokingId == nil else { return }
        pendingMonitor = monitor
        showConfirmation = true
    }

    @MainActor
    private func load() async {
        isLoading = true
        loadFailed = false
        defer { isLoading = false }
        do {
            try await viewModel.loadPairedMonitors()
        } catch {
            loadFailed = true
        }
    }

    @MainActor
    private func revoke(_ monitor: PairedMonitor) async {
        guard revokingId == nil else { return }
        revokingId = monitor.id
        defer { revokingId = nil }
        do {
            try await viewModel.revokeMonitor(monitor)
        } catch {
            revokeError = error.localizedDescription
        }
    }
}

struct PairedPersonRow<Action: View>: View {
    let name: String
    let detail: String?
    @ViewBuilder let action: () -> Action

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                details.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 12)
                action().fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 4) {
                details
                action()
            }
        }
        .padding(.vertical, 4)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.body.weight(.semibold))
            if let detail {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(Color.mioTextSecondary)
            }
        }
    }
}

struct RevokePersonLabel: View {
    var body: some View {
        Text(String(localized: "revoke", table: "Camera"))
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.mioError)
            .frame(minWidth: 44, minHeight: 44)
    }
}
