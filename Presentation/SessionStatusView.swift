import SwiftUI

// The current session takes priority over the update action.
struct SessionStatusView: View {
    @ObservedObject var model: SessionModel
    let updateAvailable: Bool
    let showAbout: () -> Void
    @Environment(\.locale) private var locale
    @ObservedObject private var localization = AppLocalization.shared

    private var showsSessionStatus: Bool { model.phase == .active || model.isRestarting }

    func title(using clock: StopTimeInput.Clock) -> String {
        model.endDate.map { localizedFormat("Active until %@", clock.time($0, dateDetail: .full)) }
            ?? localized("Until stopped manually")
    }

    var body: some View {
        Group {
            if showsSessionStatus {
                Text(title(using: StopTimeInput.Clock(locale: locale)))
                    .monospacedDigit()
                    .foregroundStyle(Color(AppStyle.Color.success))
                    .accessibilityIdentifier("WakecupSessionStatus")
            } else if !model.busy, !model.needsRecovery, !model.needsBrightnessRecovery, updateAvailable {
                let title = localization.text("Update available")
                CompactCommandButton(title: title, accessibilityTitle: title,
                    help: localization.text("About Wakecup"), identifier: "WakecupShowUpdate",
                    style: .statusLink, action: showAbout)
                    // Match the title's leading edge after AppKit's text inset.
                    .padding(.leading, -2)
            } else {
                Color.clear.frame(width: 0, height: AppStyle.Layout.headerStatusHeight)
                    .accessibilityHidden(true)
            }
        }
        .font(Font(AppStyle.Font.statusText))
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: AppStyle.Layout.headerStatusHeight)
    }
}
