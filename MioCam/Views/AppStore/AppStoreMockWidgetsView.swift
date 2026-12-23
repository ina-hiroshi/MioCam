import SwiftUI

struct AppStoreMockWidgetsView: View {
    let screen: AppStoreScreenshot

    private let nursery = AppStoreMockData.widgetCamera(AppStoreMockData.nurseryID, battery: 82)
    private let livingRoom = AppStoreMockData.widgetCamera(AppStoreMockData.livingRoomID, battery: 15)
    private let referenceDate = AppStoreMockData.referenceTime

    var body: some View {
        switch screen {
        case .widgetLarge:
            widget(.large, width: 364, height: 382)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 0, green: 1, blue: 0))
                .ignoresSafeArea()
        default:
            ZStack(alignment: .top) {
                AppStoreMockFeed(imageName: "AppStoreMockFeedLivingRoom", blurRadius: 26)
                Color.black.opacity(0.36).ignoresSafeArea()
                if screen == .widgetsLock {
                    if let event = nursery.lastEvent, let battery = nursery.batteryLevel {
                        lockScreen(elapsed: WidgetElapsed(event: event, at: referenceDate).text, battery: battery)
                    }
                } else {
                    VStack(spacing: 20) {
                        HStack(spacing: 24) {
                            widget(.small, width: 170, height: 170, selectedID: nursery.id)
                            widget(.small, width: 170, height: 170, selectedID: livingRoom.id)
                        }
                        widget(.medium, width: 364, height: 170)
                    }
                    .padding(.top, 14)
                }
            }
        }
    }

    private func widget(
        _ size: CareWidgetView.Size, width: CGFloat, height: CGFloat, selectedID: String? = nil
    ) -> some View {
        let palette = WidgetPalette(dark: false, standBy: false, monochrome: false)
        return CareWidgetView(
            snapshot: WidgetSnapshot(generatedAt: referenceDate, cameras: [nursery, livingRoom]),
            date: referenceDate, size: size, selectedID: selectedID
        )
        .frame(width: width, height: height)
        .background(palette.background)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private func lockScreen(elapsed: String, battery: Int) -> some View {
        let inline = WidgetCopy.string("inline", nursery.displayName,
                                       WidgetCopy.string("since_cry"), elapsed)
        let detail = String(
            format: String(localized: "lock_last_cry", table: "Store"),
            locale: Locale.current, elapsed
        )
        return VStack(spacing: 0) {
            Label(inline, systemImage: "drop")
                .accessibilityLabel(WidgetCopy.string("inline", WidgetCopy.string("bedroom"),
                                                      WidgetCopy.string("since_cry"), elapsed))
                .font(.system(size: 17, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(verbatim: "9:41")
                .font(.system(size: 96, weight: .semibold, design: .rounded).monospacedDigit())
                .tracking(-2.9)
                .padding(.top, 2)
                .padding(.bottom, 16)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 13) {
                ZStack {
                    Circle().strokeBorder(.white.opacity(0.35), lineWidth: 5)
                    Circle().trim(from: 0, to: CGFloat(battery) / 100)
                        .stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .padding(2.5)
                        .rotationEffect(.degrees(-90))
                    accessoryValue(battery.formatted(), icon: "video")
                }
                .padding(3)
                .frame(width: 72, height: 72)
                .background(.black.opacity(0.2), in: Circle())
                .accessibilityLabel(WidgetCopy.string("battery", battery.formatted(.percent.scale(1))))

                accessoryValue(elapsed, icon: "drop")
                    .frame(width: 72, height: 72)
                    .background(.black.opacity(0.2), in: Circle())
                    .accessibilityLabel(detail)

                VStack(alignment: .leading, spacing: 0) {
                    Text(nursery.displayName).accessibilityLabel(nursery.name).font(.system(size: 13))
                    Text(detail).font(.system(size: 16, weight: .bold))
                    Spacer(minLength: 0)
                    WidgetWave(
                        camera: nursery, end: referenceDate,
                        palette: WidgetPalette(dark: false, standBy: false, monochrome: true)
                    )
                    .colorInvert()
                    .frame(height: 20)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .frame(width: 158, height: 72, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
        .foregroundStyle(.white)
        .padding(.top, 6)
        .frame(width: 364)
    }

    private func accessoryValue(_ value: String, icon: String) -> some View {
        VStack(spacing: 2) {
            Image(systemName: icon).font(.system(size: 17))
                .accessibilityHidden(true)
            Text(value).font(.system(size: 19, weight: .bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(6)
        .accessibilityElement(children: .combine)
    }
}
