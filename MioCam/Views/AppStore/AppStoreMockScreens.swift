import SwiftUI

enum AppStoreMockData {
    static let nurseryID = "cam-nursery-01"
    static let livingRoomID = "cam-living-01"
    static let entryID = "cam-entry-01"
    static let pairingCode = "ABC123"

    static var cameraNames: [String: String] {
        [
            nurseryID: String(localized: "nursery_camera", table: "Store"),
            livingRoomID: String(localized: "living_room_camera", table: "Store"),
            entryID: String(localized: "entry_camera", table: "Store"),
        ]
    }

    static var records: [CareEvent] {
        [
            event("1", nurseryID, .cry, day: 4, hour: 9, minute: 12),
            event("2", livingRoomID, .bark, day: 4, hour: 8, minute: 46),
            event("3", nurseryID, .cry, day: 4, hour: 7, minute: 28),
            event("4", livingRoomID, .meow, day: 3, hour: 21, minute: 4),
            event("5", nurseryID, .cry, day: 3, hour: 18, minute: 32),
            event("6", livingRoomID, .bark, day: 3, hour: 16, minute: 10),
        ]
    }

    static var referenceTime: Date { date(day: 4, hour: 9, minute: 41) }
    static var entryLastSeen: Date { date(day: 3, hour: 22, minute: 40) }

    static func widgetCamera(_ id: String, battery: Int) -> WidgetCamera {
        let events = records.reversed().filter { $0.cameraId == id }.map { event in
            let kind: WidgetVoice
            switch event.kind {
            case .cry: kind = .cry
            case .bark: kind = .bark
            case .meow: kind = .meow
            }
            return WidgetEvent(kind: kind, at: event.occurredAt)
        }
        let start = referenceTime.addingTimeInterval(-CareTimeline.duration)
        return WidgetCamera(
            id: id, name: cameraNames[id, default: ""], isOnline: true,
            lastSeenAt: referenceTime, batteryLevel: battery, lastEvent: events.last,
            events: events.filter { $0.at >= start && $0.at <= referenceTime }
        )
    }

    private static func date(day: Int, hour: Int, minute: Int) -> Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(
            year: 2025, month: 12, day: day, hour: hour, minute: minute
        ))!
    }

    private static func event(
        _ id: String, _ cameraID: String, _ kind: CareSoundKind,
        day: Int, hour: Int, minute: Int
    ) -> CareEvent {
        CareEvent(id: id, cameraId: cameraID, kind: kind, occurredAt: date(
            day: day, hour: hour, minute: minute
        ))
    }
}

struct AppStoreMockLiveView: View {
    let isLivingRoom: Bool

    var body: some View {
        GeometryReader { geometry in
            let cameraID = isLivingRoom ? AppStoreMockData.livingRoomID : AppStoreMockData.nurseryID
            ZStack {
                AppStoreMockFeed(
                    imageName: isLivingRoom ? "AppStoreMockFeedLivingRoom" : "AppStoreMockFeedNursery"
                )
                LiveChrome(
                    cameraName: AppStoreMockData.cameraNames[cameraID, default: ""],
                    batteryLevel: isLivingRoom ? 15 : 82,
                    isAudioOn: true,
                    isMicActive: false,
                    isPiPAvailable: true,
                    isLandscape: geometry.size.width > geometry.size.height,
                    actions: LiveChromeActions.preview
                )
            }
        }
    }
}

struct AppStoreMockMonitorListView: View {
    var body: some View {
        List {
            Section {
                camera(AppStoreMockData.nurseryID, online: true, battery: 82,
                       latest: AppStoreMockData.records.first { $0.cameraId == AppStoreMockData.nurseryID })
                camera(AppStoreMockData.livingRoomID, online: true, battery: 15,
                       latest: AppStoreMockData.records.first { $0.cameraId == AppStoreMockData.livingRoomID })
                camera(AppStoreMockData.entryID, online: false, battery: nil,
                       lastSeen: AppStoreMockData.entryLastSeen)
            }
            Section {
                NavigationLink {
                    AppStoreMockRecordsView()
                } label: {
                    Label(String(localized: "records_link", table: "Store"), systemImage: "list.bullet")
                        .frame(minHeight: 44)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.mioPrimary.ignoresSafeArea())
        .foregroundStyle(Color.mioTextPrimary)
        .navigationTitle(String(localized: "cameras", table: "Store"))
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {} label: {
                    Label(String(localized: "scan_qr", table: "Store"), systemImage: "qrcode.viewfinder")
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
        }
    }

    private func camera(
        _ id: String, online: Bool, battery: Int?,
        latest: CareEvent? = nil, lastSeen: Date? = nil
    ) -> some View {
        CameraRow(
            name: AppStoreMockData.cameraNames[id, default: ""],
            isOnline: online, batteryLevel: battery, latest: latest, lastSeen: lastSeen,
            referenceDate: AppStoreMockData.referenceTime
        )
        .listRowBackground(Color.mioSecondaryBg)
    }
}

struct AppStoreMockRecordsView: View {
    @State private var notifications = true

    var body: some View {
        RecordsList(
            records: AppStoreMockData.records,
            cameraNames: AppStoreMockData.cameraNames,
            hasMore: false,
            onLoadMore: {},
            referenceDate: AppStoreMockData.referenceTime
        )
        .navigationTitle(String(localized: "records", table: "Store"))
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    notifications.toggle()
                } label: {
                    Label(notificationLabel, systemImage: notifications ? "bell" : "bell.slash")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityValue(notificationLabel)
            }
        }
    }

    private var notificationLabel: String {
        notifications
            ? String(localized: "notifications_on", table: "Store")
            : String(localized: "notifications_off", table: "Store")
    }
}

struct AppStoreMockPairedPeopleView: View {
    @State private var showQR = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        List {
            Section {
                person(String(localized: "person_one", table: "Store"),
                       detail: String(localized: "person_connected", table: "Store"))
                person(String(localized: "person_two", table: "Store"),
                       detail: String(localized: "person_paired_december", table: "Store"))
                person(String(localized: "person_three", table: "Store"),
                       detail: String(localized: "person_paired_november", table: "Store"))
            }
            Section {
                Button {
                    showQR = true
                } label: {
                    Label(String(localized: "add_person", table: "Store"), systemImage: "qrcode")
                        .frame(minHeight: 44)
                }
                .listRowBackground(Color.mioSecondaryBg)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.mioPrimary.ignoresSafeArea())
        .foregroundStyle(Color.mioTextPrimary)
        .navigationTitle(String(localized: "paired_people", table: "Store"))
        .sheet(isPresented: $showQR) { AppStoreMockQRSheetView() }
    }

    private func person(_ name: String, detail: String) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.body.weight(.semibold))
                Text(detail).font(.subheadline)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(role: .destructive) {} label: {
                Text(String(localized: "revoke", table: "Store"))
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Color.mioTextPrimary)
        }
        .listRowBackground(Color.mioSecondaryBg)
    }
}

struct AppStoreMockQRSheetView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    Text(String(localized: "qr_instruction"))
                        .multilineTextAlignment(.center)

                    if let qrImage = QRCodeGenerator.generateQRCode(
                        cameraId: AppStoreMockData.nurseryID,
                        pairingCode: AppStoreMockData.pairingCode
                    ) {
                        Image(uiImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 220)
                            .padding(16)
                            .background(Color.mioSecondaryBg, in: RoundedRectangle(cornerRadius: 16))
                            .environment(\.colorScheme, .light)
                            .accessibilityLabel(String(localized: "qr_code_title"))
                    }

                    VStack(spacing: 8) {
                        Text(String(localized: "pairing_alternative"))
                        Text(AppStoreMockData.nurseryID).font(.body.monospaced())
                        Text(AppStoreMockData.pairingCode).font(.headline.monospaced())
                    }
                    .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(24)
            }
            .foregroundStyle(Color.mioTextPrimary)
            .background(Color.mioPrimary.ignoresSafeArea())
            .navigationTitle(String(localized: "qr_code_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text(String(localized: "close")).frame(minWidth: 44, minHeight: 44)
                    }
                }
            }
        }
    }
}

struct AppStoreMockFeed: View {
    let imageName: String
    var blurRadius: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            Image(imageName)
                .resizable()
                .scaledToFill()
                .frame(width: geometry.size.width, height: geometry.size.height)
                .blur(radius: blurRadius, opaque: true)
                .clipped()
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
