import AppKit
import SwiftUI

struct SessionActionsView: View {
    @ObservedObject var model: SessionModel
    @ObservedObject private var localization = AppLocalization.shared

    var body: some View {
        controls
            // Keep the native button chrome while letting the custom label set the height.
            .controlSize(.mini)
            .buttonBorderShape(.capsule)
            .frame(height: AppStyle.Layout.sessionActionAreaHeight)
    }

    @ViewBuilder private var controls: some View {
        if model.isReturningControl || model.needsBrightnessRecovery || model.needsRecovery {
            primaryButton.prominentSessionAction()
        } else if model.showsSettingsActions {
            HStack(spacing: AppStyle.Layout.cardSpacing) {
                button(localized("Cancel edits")) {
                    AppStyle.commitActiveFieldEditor(in: NSApp.keyWindow)
                    model.discardSettingsDraft()
                }
                .neutralSessionAction()
                .disabled(!model.canEditSettingsDraft)
                .accessibilityIdentifier("WakecupCancelSettings")

                button(localized("Apply")) {
                    AppStyle.commitActiveFieldEditor(in: NSApp.keyWindow)
                    model.applySettingsDraft()
                }
                .prominentSessionAction()
                .disabled(!model.canApplySettingsDraft)
                .accessibilityIdentifier("WakecupApplySettings")
            }
        } else if let seconds = model.backlightCountdown {
            countdownButton(seconds)
        } else if model.phase == .active {
            primaryButton
                .neutralSessionAction()
        } else {
            primaryButton.prominentSessionAction()
        }
    }

    private var primaryButton: some View {
        let helper = model.helperStatus
        return button(actionTitle, action: performPrimaryAction)
            .disabled(model.installingUpdate || model.isRestarting || helper.working || model.statusPhase.showsProgress
                || (model.needsRecovery && model.busy)
                || (!model.busy && !model.needsRecovery && !model.needsBrightnessRecovery
                    && (model.startPowerRestriction != nil || model.startThermalRestricted || model.isDisplayTransitioning || !model.durationInputIsValid
                    || (model.closedLid && helper.selected && helper.checking))))
        .accessibilityIdentifier("WakecupPrimaryAction")
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            actionLabel {
                Text(title).font(Font(AppStyle.Font.primaryAction))
            }
        }
    }

    private func countdownButton(_ seconds: Int) -> some View {
        let remaining = localizedFormat("%ld s", seconds)
        let message = localizedFormat("Backlight turns off in %@", remaining)
        var caption = AttributedString(message)
        if let range = caption.range(of: remaining) {
            caption[range].inlinePresentationIntent = .stronglyEmphasized
        }

        return Button {
            model.cancelBacklightCountdown()
        } label: {
            actionLabel {
                VStack(spacing: AppStyle.Layout.sessionCountdownLineSpacing) {
                    Text(localized("Cancel backlight countdown")).font(Font(AppStyle.Font.primaryAction))
                    Text(caption)
                        .font(Font(AppStyle.Font.supportingText))
                        .monospacedDigit()
                }
            }
        }
        .neutralSessionAction()
        .accessibilityLabel(localized("Cancel turning off the backlight"))
        .accessibilityValue(message)
        .accessibilityIdentifier("WakecupCancelBacklightCountdown")
    }

    private func actionLabel(@ViewBuilder content: () -> some View) -> some View {
        content()
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: AppStyle.Layout.sessionActionLabelHeight)
    }

    var actionTitle: String {
        if model.isReturningControl && !model.phase.isBusy && model.isBacklightOff {
            return localized("Restoring brightness…")
        }
        if model.needsBrightnessRecovery { return localized("Restore brightness") }
        if model.needsRecovery { return localized("Restore Normal Sleep") }
        if model.isRestarting || model.phase == .active || model.statusPhase == .stopping { return localized("Stop") }
        return localized("Start")
    }

    private func performPrimaryAction() {
        AppStyle.commitActiveFieldEditor(in: NSApp.keyWindow)
        if model.needsBrightnessRecovery { model.restoreBrightness() }
        else if model.needsRecovery { model.recover() }
        else if model.busy {
            if !model.showsSettingsActions && model.backlightCountdown == nil { model.stop() }
        } else { model.start() }
    }
}

private extension View {
    func prominentSessionAction() -> some View {
        buttonStyle(.borderedProminent)
            .tint(Color(nsColor: AppStyle.Color.prominentAction))
    }

    func neutralSessionAction() -> some View {
        buttonStyle(.bordered)
            .tint(Color(nsColor: AppStyle.Color.neutralAction))
            .overlay {
                Capsule(style: .circular)
                    .strokeBorder(Color(nsColor: AppStyle.Color.neutralActionBorder), lineWidth: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

struct SessionSettingsFooter: View {
    let showHelp: () -> Void
    @ObservedObject private var localization = AppLocalization.shared

    var body: some View {
        Button(action: showHelp) {
            Text(localized("Mac won’t sleep with Wakecup off?"))
                .font(Font(AppStyle.Font.emphasizedBody))
                .frame(maxWidth: .infinity, minHeight: MenuLayout.helpLinkHeight, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.link)
        .padding(.horizontal, AppStyle.Layout.cardInset + AppStyle.Layout.panelInset)
        .padding(.bottom, AppStyle.Layout.panelInset)
    }
}

struct SessionFeedback: Equatable {
    enum Style { case notice, progress, error }
    enum Placement { case primaryAction, footer }

    let text: String
    let style: Style
    let placement: Placement
    let resultSequence: Int?
    let expires: Bool

    init(_ text: String, _ style: Style = .notice, placement: Placement = .footer,
         resultSequence: Int? = nil, expires: Bool = false) {
        self.text = text
        self.style = style
        self.placement = placement
        self.resultSequence = resultSequence
        self.expires = expires
    }

    static func current(for model: SessionModel, placement: Placement, hiddenThrough: Int = 0) -> Self? {
        switch placement {
        case .primaryAction: actionFeedback(for: model)
        case .footer: operationFeedback(for: model, hiddenThrough: hiddenThrough)
        }
    }

    private static func actionFeedback(for model: SessionModel) -> Self? {
        if model.waitingForPassword {
            return SessionFeedback(localized("Confirm the macOS prompt"), placement: .primaryAction)
        }
        if model.needsBrightnessRecovery {
            let message = localized("Restore brightness to continue.")
            let shortcutHint = model.displayShortcut.map { localizedFormat("Press %@ to restore brightness.", $0.displayName) }
            return SessionFeedback([message, shortcutHint].compactMap { $0 }.joined(separator: " "), .error, placement: .primaryAction)
        }
        if model.needsRecovery, !model.recoveryInProgress {
            return SessionFeedback(localized("Restore normal sleep to continue."), .error, placement: .primaryAction)
        }
        if model.closedLidChangeBlocked {
            return SessionFeedback(localized("Open the lid before changing closed-lid mode."), placement: .primaryAction)
        }
        if let restriction = model.draftPowerRestriction ?? model.startPowerRestriction {
            return SessionFeedback(powerNotice(restriction), placement: .primaryAction)
        }
        if model.startThermalRestricted {
            return SessionFeedback(localized("Wait for the Mac to cool before starting Wakecup."), placement: .primaryAction)
        }
        return nil
    }

    private static func operationFeedback(for model: SessionModel, hiddenThrough: Int) -> Self? {
        if model.isReturningControl {
            return SessionFeedback(SessionModel.returningControlMessage.text(using: localized), .progress)
        }
        // The authorization notice already explains this operation above the settings.
        if model.waitingForPassword { return nil }
        if model.isRestarting || (model.settingsApplying && model.phase == .active) {
            return SessionFeedback(localized("Applying settings…"), .progress)
        }
        if model.recoveryInProgress {
            return SessionFeedback(localized("Restoring normal sleep…"), .progress)
        }
        if model.phase == .authorizing {
            return SessionFeedback(localized("Starting session"), .progress)
        }
        let results: [(SessionModel.OperationNotice?, Style, Bool)] = [
            (model.phase != .active ? model.sessionNotice : nil, model.phase == .failed ? .error : .notice, false),
            (model.settingsNotice, .error, false),
            (model.displayNotice, .error, false),
            (model.loginError, .error, true),
            (model.helperChangeError, .error, true)
        ]
        return results.compactMap { result, style, expires -> SessionFeedback? in
            guard let result, result.sequence > hiddenThrough else { return nil }
            return SessionFeedback(result.message.text(using: localized), style, resultSequence: result.sequence, expires: expires)
        }.max { ($0.resultSequence ?? 0) < ($1.resultSequence ?? 0) }
    }

    private static func powerNotice(_ restriction: PowerRestriction) -> String {
        switch restriction {
        case .chargerRequired:
            localized("Connect power or enable Keep awake on battery.")
        case .lowCharge(let threshold):
            localizedFormat("Connect power or lower the %d%% battery limit.", threshold)
        case .powerUnavailable:
            localized("Could not read the power source. Wait for power data.")
        case .chargeUnavailable:
            localized("Could not read the battery charge. Connect power or wait for charge data.")
        case .invalidThreshold:
            localized("Choose a battery stop threshold between 10% and 90%.")
        }
    }

    var topInset: CGFloat { placement == .footer ? AppStyle.Layout.cardSpacing : 0 }
    var height: CGFloat { topInset + rowHeight + AppStyle.Layout.cardSpacing }

    var rowHeight: CGFloat { min(naturalRowHeight, MenuLayout.maximumFeedbackHeight) }

    var naturalRowHeight: CGFloat {
        guard style != .progress else { return MenuLayout.feedbackRowHeight }
        let iconWidth = style == .error ? MenuLayout.iconSize + MenuLayout.headingSpacing : 0
        let dismissWidth = resultSequence == nil ? 0 : DismissMessageButton.size + MenuLayout.headingSpacing
        let width = MenuLayout.width - 2 * (AppStyle.Layout.panelInset + AppStyle.Layout.cardInset) - iconWidth - dismissWidth
        let bounds = (text as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: AppStyle.Font.supportingText]
        )
        return max(MenuLayout.feedbackRowHeight, ceil(bounds.height) + 8)
    }

}

struct SessionFeedbackView: View {
    let feedback: SessionFeedback?
    var outgoing = false
    var dismiss: ((Int) -> Void)?

    var body: some View {
        if let feedback {
            MenuCard {
                feedbackRow(feedback)
            }
            .padding(.horizontal, AppStyle.Layout.panelInset)
            .padding(.top, feedback.topInset)
            .padding(.bottom, AppStyle.Layout.cardSpacing)
            .allowsHitTesting(!outgoing)
            .accessibilityHidden(outgoing)
        }
    }

    private func feedbackRow(_ feedback: SessionFeedback) -> some View {
        HStack(spacing: MenuLayout.headingSpacing) {
            if feedback.naturalRowHeight > MenuLayout.maximumFeedbackHeight {
                ScrollView {
                    feedbackLabel(feedback)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 4)
            } else {
                feedbackLabel(feedback).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let sequence = feedback.resultSequence, let dismiss {
                DismissMessageButton { dismiss(sequence) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: feedback.rowHeight)
        .padding(.horizontal, AppStyle.Layout.cardInset)
    }

    private func feedbackLabel(_ feedback: SessionFeedback) -> some View {
        HStack(spacing: MenuLayout.headingSpacing) {
            switch feedback.style {
            case .progress:
                ProgressView().controlSize(.small).accessibilityHidden(true)
            case .error:
                Image(systemName: "exclamationmark.circle")
                    .frame(width: MenuLayout.iconSize)
                    .accessibilityHidden(true)
            case .notice:
                EmptyView()
            }
            if feedback.style == .error || feedback.style == .notice {
                Text(feedback.text).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(feedback.text).lineLimit(2)
            }
        }
        .font(Font(AppStyle.Font.supportingText))
        .foregroundStyle(Color(nsColor: feedback.style == .error ? AppStyle.Color.error : AppStyle.Color.stateDetailText))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("WakecupSessionNotice")
        .help(feedback.text)
    }

}

struct DismissMessageButton: View {
    static let size: CGFloat = 20
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(Font(AppStyle.Font.supportingText))
                .foregroundStyle(.secondary)
                .frame(width: Self.size, height: Self.size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(localized("Dismiss message"))
        .accessibilityIdentifier("WakecupDismissMessage")
        .help(localized("Dismiss message"))
    }
}
