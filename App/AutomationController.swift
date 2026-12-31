import Foundation

/// Both command-line clients use the application model that owns the current session.
final class AutomationController {
    private static let mcpKey = "mcpEnabled"
    private static let mcpSessionKey = "mcpSession"
    private static let mcpBuildKey = "mcpSessionBuild"
    private static var currentBuild: String {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "local"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "\(version):\(build)"
    }
    private unowned let model: SessionModel
    private let defaults: UserDefaults
    private let build: String
    private var mcpSession: UUID?

    init(model: SessionModel, defaults: UserDefaults = .standard, build: String = AutomationController.currentBuild) {
        self.model = model
        self.defaults = defaults
        self.build = build
        guard defaults.bool(forKey: Self.mcpKey) else { return }
        if defaults.string(forKey: Self.mcpBuildKey) == build,
           let stored = defaults.string(forKey: Self.mcpSessionKey), let session = UUID(uuidString: stored) {
            mcpSession = session
        } else {
            // A running bridge keeps the tool definitions from the build that launched it.
            renewMCPSession()
        }
    }

    var mcpEnabled: Bool {
        get { mcpSession != nil }
        set {
            guard newValue != mcpEnabled else { return }
            defaults.set(newValue, forKey: Self.mcpKey)
            if newValue {
                renewMCPSession()
            } else {
                defaults.removeObject(forKey: Self.mcpSessionKey)
                defaults.removeObject(forKey: Self.mcpBuildKey)
                mcpSession = nil
            }
        }
    }

    private func renewMCPSession() {
        let session = UUID()
        defaults.set(session.uuidString, forKey: Self.mcpSessionKey)
        defaults.set(build, forKey: Self.mcpBuildKey)
        mcpSession = session
    }

    func receive(_ envelope: AutomationEnvelope) -> AutomationReply {
        guard envelope.viaMCP else { return execute(envelope.request, viaMCP: false) }
        guard let mcpSession else {
            return AutomationReply(outcome: .rejected, message: "Enable MCP in the Wakecup settings menu.")
        }
        if envelope.mcpSession == nil && envelope.request.action == .status {
            return AutomationReply(outcome: .completed, mcpSession: mcpSession)
        }
        guard envelope.mcpSession == mcpSession else {
            return AutomationReply(outcome: .rejected, message: "Reconnect the Wakecup MCP server.")
        }
        return execute(envelope.request, viaMCP: true)
    }

    private func execute(_ request: AutomationRequest, viaMCP: Bool) -> AutomationReply {
        do {
            let operation = try perform(request)
            if case .rejected(let issue) = operation, issue.cause == .recoveryRequired {
                let hint = viaMCP ? "Use wakecup_restore_sleep in MCP." : "Use restore-sleep in the CLI."
                return AutomationReply(outcome: .rejected, message: issue.text(using: { $0 }) + " " + hint, status: status())
            }
            guard let result = describe(operation) else {
                return AutomationReply(outcome: .rejected,
                    message: "Disabling the thermal cutoff lets Wakecup continue the session even if macOS reports critical heat. The timer, battery cutoff, and built-in macOS protection remain active. Confirm the risk before retrying.",
                    status: status(), code: "confirmation_required")
            }
            return AutomationReply(outcome: result.outcome, message: summary(result), status: status())
        } catch {
            return AutomationReply(outcome: .rejected, message: error.localizedDescription, status: status())
        }
    }

    private func perform(_ request: AutomationRequest) throws -> SessionOperationResult {
        switch request.action {
        case .status, .helperStatus:
            return .completed
        case .start, .configure, .adjust:
            let end = try endTime(for: request)
            if request.action == .configure, end == nil, request.closedLid == nil, request.allowBattery == nil,
               request.threshold == nil, request.display == nil {
                throw WakecupError(message: "Specify a setting to change.")
            }
            return try model.applySettings(endTime: end, closedLid: request.closedLid, allowBattery: request.allowBattery,
                threshold: request.threshold, displayMode: request.display, starting: request.action == .start)
        case .stop:
            return model.stop()
        case .setThermalStop:
            guard let level = request.thermalStopLevel else { throw WakecupError(message: "Choose a thermal cutoff.") }
            if request.acceptThermalRisk == true && level != .disabled {
                throw WakecupError(message: "Thermal risk confirmation applies only when disabling the cutoff.")
            }
            return model.setThermalStopLevel(level, confirmation: request.acceptThermalRisk == true ? .remember : nil)
        case .restoreBrightness:
            return model.restoreBrightness()
        case .cancelBlackout:
            return model.cancelBacklightCountdown()
        case .setShortcut:
            guard let shortcut = request.shortcut else { throw WakecupError(message: "A restore shortcut is required.") }
            guard let current = shortcut.current else { throw DisplayHotKeyError.invalid }
            return try model.setDisplayShortcut(current)
        case .clearShortcut:
            return try model.setDisplayShortcut(nil)
        case .helperUse:
            guard let enabled = request.useHelper else {
                throw WakecupError(message: "The requested helper mode is unavailable.")
            }
            return model.setHelperMode(enabled)
        case .helperInstall: return model.changeHelperInstallation(.install)
        case .helperUpdate: return model.changeHelperInstallation(.update)
        case .helperRemove: return model.changeHelperInstallation(.remove)
        case .restoreSleep:
            return model.recover()
        }
    }

    private func endTime(for request: AutomationRequest) throws -> EndTimeSelection.Choice? {
        if request.action == .adjust {
            guard model.phase == .active, let end = model.endDate, let seconds = request.seconds else {
                throw WakecupError(message: "An active timer with a deadline and an adjustment are required.")
            }
            guard seconds.magnitude >= UInt(EndTimeSelection.minimumDurationSeconds) else {
                throw WakecupError(message: "Adjust the timer by at least \(EndTimeSelection.minimumDurationSeconds) seconds.")
            }
            return .date(end.addingTimeInterval(Double(seconds)))
        }
        guard request.indefinite != false else {
            throw WakecupError(message: "Use indefinite=true to remove the time limit.")
        }
        let specified = [request.seconds != nil, request.until != nil, request.indefinite == true].filter { $0 }.count
        guard specified <= 1, specified == 1 || request.action != .start else {
            throw WakecupError(message: "Choose one of duration, end time, or indefinitely.")
        }
        if let seconds = request.seconds {
            try EndTimeSelection.validateDuration(seconds)
            return .duration(seconds: seconds)
        }
        if let date = request.until { return .date(date) }
        return request.indefinite == true ? .preset(.indefinitely, date: nil) : nil
    }

    private func describe(_ result: SessionOperationResult) -> AutomationStatus.SettingsOperation? {
        switch result {
        case .completed: .init(outcome: .completed, message: nil)
        case .pending(let notice): .init(outcome: .pending, message: text(notice))
        case .rejected(let issue): .init(outcome: .rejected, message: text(issue))
        case .partiallyApplied(let issue):
            .init(outcome: .partiallyApplied,
                  message: issue.text(using: { $0 }) + (model.phase == .active ? " Retry only the settings that did not change." : ""))
        case .confirmationRequired: nil
        }
    }

    private func summary(_ result: AutomationStatus.SettingsOperation) -> String? {
        guard result.outcome == .partiallyApplied, !model.phase.isBusy,
              let sessionMessage = text(model.message), let issue = result.message else { return result.message }
        return sessionMessage + "\n" + issue
    }

    private func status() -> AutomationStatus {
        let phase = model.recoveryInProgress ? "recovering" : model.isRestarting ? "restarting" : model.statusPhase.rawValue
        let helper = model.helperStatus
        let settingsOperation = model.settingsResult.flatMap(describe)
        let sessionMessage = text(model.message)
        return AutomationStatus(phase: phase,
            endTime: model.endDate, remainingSeconds: model.remaining, closedLid: model.closedLid,
            allowBattery: model.allowBattery, threshold: Int(model.threshold), batteryPercent: model.power?.percent,
            onAC: model.power?.onAC, display: model.displayMode, shortcut: model.displayShortcut.map(LegacyDisplayShortcut.init),
            backlightOff: model.isBacklightOff, blackoutCountdown: model.backlightCountdown,
            helperState: helper.state.rawValue, helperSelected: helper.selected,
            helperWorking: helper.working, helperChecking: helper.checking, helperDetail: helper.detail,
            helperInstallationError: helper.installationError, needsRecovery: model.needsRecovery, mcpEnabled: mcpEnabled,
            settingsApplying: model.settingsApplying, displayTransitioning: model.isDisplayTransitioning,
            settingsPartiallyApplied: settingsOperation?.outcome == .partiallyApplied,
            message: text(model.isReturningControl ? SessionModel.returningControlMessage : model.priorityStopMessage)
                ?? settingsOperation.flatMap(summary)
                ?? sessionMessage
                ?? text(model.displayControlError ?? model.loginError?.message),
            thermalStopLevel: model.thermalStopLevel,
            thermalStopConfirmationNeeded: model.requiresThermalStopConfirmation && model.thermalStopLevel != .disabled,
            settingsOperation: settingsOperation, sessionMessage: sessionMessage)
    }

    private func text(_ message: SessionMessage?) -> String? { message?.text(using: { $0 }) }
}
