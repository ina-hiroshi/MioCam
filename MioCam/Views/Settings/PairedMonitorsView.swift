import SwiftUI

struct PairedMonitorsView: View {
    @ObservedObject var viewModel: CameraViewModel
    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var revokeError: String?
    @State private var pendingMonitor: PairedMonitor?
    @State private var showConfirmation = false
    @State private var revokingId: String?

    var body: some View {
        List {
            if isLoading {
                ProgressView()
            } else if loadFailed {
                Text(String(localized: "paired_monitors_load_failed"))
                Button(String(localized: "retry")) { Task { await load() } }
            } else if viewModel.pairedMonitors.isEmpty {
                Text(String(localized: "paired_monitors_empty"))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.pairedMonitors) { monitor in
                    row(for: monitor)
                }
            }
        }
        .navigationTitle(String(localized: "paired_monitors_title"))
        .task { await load() }
        .alert(
            String(format: String(localized: "paired_monitors_revoke_title"), name(for: pendingMonitor)),
            isPresented: $showConfirmation,
            presenting: pendingMonitor
        ) { monitor in
            Button(String(localized: "paired_monitors_revoke"), role: .destructive) {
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

    private func row(for monitor: PairedMonitor) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(name(for: monitor))
                    .font(.body)
                if viewModel.connectedMonitors.contains(where: { $0.monitorUserId == monitor.id }) {
                    Text(String(localized: "paired_monitors_connected"))
                        .font(.subheadline)
                        .foregroundStyle(Color.mioSuccess)
                }
                if let date = monitor.pairedAt {
                    Text(date, style: .date)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if revokingId == monitor.id {
                ProgressView()
            } else {
                Button(role: .destructive) {
                    confirm(monitor)
                } label: {
                    Text(String(localized: "paired_monitors_revoke"))
                        .font(.body)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(revokingId != nil)
            }
        }
        .swipeActions(allowsFullSwipe: false) {
            Button {
                confirm(monitor)
            } label: {
                Text(String(localized: "paired_monitors_revoke"))
            }
            .tint(.red)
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
