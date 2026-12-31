import AppKit
import Foundation
import ServiceManagement

@main struct SessionModelTests {
    static func main() {
        do { try run() }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    private static func thermalStopCancelsLidRestart() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.editClosedLid(true)
        model.start()
        try environment.publish(.active)
        model.tick()
        model.editClosedLid(false)
        model.applySettingsDraft()
        try expect(model.isRestarting && model.phase == .stopping, "The guardian must be stopping for a lid-mode change")
        guard case .rejected = model.setThermalStopLevel(.serious) else {
            throw WakecupError(message: "A thermal preference cannot change while restarting")
        }
        let control = try environment.sessions.last!.read("control.json", as: SessionControl.self)
        try expect(model.thermalStopLevel == .critical && control.stop && control.thermalStopLevel == nil,
                   "Rejecting the new preference must preserve the existing stop and cutoff")
        let cancellations = environment.authorizationCancellations
        environment.thermalState = .critical
        environment.checkTemperature()
        model.tick()
        try expect(!model.isRestarting && model.phase == .stopping && model.closedLid,
                   "A critical temperature must cancel the restart while waiting for the old guardian")
        try expect(environment.authorizationCancellations == cancellations && !environment.assertionsActive,
                   "Thermal cancellation releases local assertions while the guardian restores system sleep")
        environment.thermalState = .nominal
        try environment.publish(.stopped, restored: true)
        model.tick()
        try expect(model.phase == .idle && !environment.assertionsActive && model.message?.key == "Wakecup stopped because the Mac is too hot.",
                   "Cooling before the guardian reply must not resume the timer or replace the thermal reason")
    }

    private static func thermalStopWhileMainIsBlocked() throws {
        for closedLid in [false, true] {
            let environment = try SessionTestEnvironment()
            let hot = DispatchSemaphore(value: 0)
            let released = DispatchSemaphore(value: 0)
            let requestedBrightnessRestore = DispatchSemaphore(value: 0)
            environment.onAssertionsStopped = { released.signal() }
            var operations = environment.operations
            operations.scheduleThermalChecks = SessionOperations.backgroundThermalChecks
            operations.readThermalState = {
                guard hot.wait(timeout: .now()) == .success else { return .nominal }
                hot.signal()
                return .critical
            }
            operations.restoreBacklightAfterThermalStop = { requestedBrightnessRestore.signal() }
            let model = SessionModel(defaults: environment.defaults, operations: operations, helper: isolatedHelper(environment.defaults))
            model.editClosedLid(closedLid)
            model.start()
            if closedLid {
                try environment.publish(.active)
                model.tick()
            }
            try expect(model.phase == .active && environment.assertionsActive, "The session must own its local assertions before heat")
            hot.signal()
            // Deliberately do not run the main event loop or call model.tick().
            try expect(released.wait(timeout: .now() + 3) == .success
                       && requestedBrightnessRestore.wait(timeout: .now() + 1) == .success
                       && model.phase == .active && !environment.assertionsActive,
                       "With the main thread blocked, polling must release assertions and queue brightness restoration")
            if let files = environment.sessions.last {
                let timeout = DispatchTime.now() + 2
                while (try files.read("control.json", as: SessionControl.self)).thermalStopRequested != true {
                    try expect(DispatchTime.now() < timeout, "The background worker must notify the guardian while main is blocked")
                    Thread.sleep(forTimeInterval: 0.01)
                }
                try environment.publish(.stopped, restored: true)
            }
            model.tick()
            try expect(model.phase == .idle && model.message?.key == SessionTermination.thermal.text,
                       "The model must publish the cause once main can run")
        }
    }

    private static func thermalStopReportsCurrentReason() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        let automation = AutomationController(model: model, defaults: environment.defaults)
        automation.mcpEnabled = true
        let handshake = automation.receive(.init(request: .init(action: .status), viaMCP: true))
        model.editClosedLid(false)
        model.start()
        environment.lidIsClosed = true
        model.editClosedLid(true)
        model.applySettingsDraft()
        try expect(!model.canApplySettingsDraft && model.settingsMessage?.key == "Open the lid before changing closed-lid mode.",
                   "Apply eligibility must reflect the lid restriction")

        environment.thermalState = .critical
        environment.checkTemperature()
        environment.power = PowerState(onAC: false, percent: 10)
        model.tick()
        try expect(model.settingsMessage == nil && model.startPowerRestriction != nil,
                   "The thermal stop must discard the old settings error even when the battery is low")
        let cli = automation.receive(.init(request: .init(action: .status), viaMCP: false))
        let mcp = automation.receive(.init(request: .init(action: .status), viaMCP: true, mcpSession: handshake.mcpSession))
        let reason = "Wakecup stopped because the Mac is too hot."
        try expect(cli.status?.message == reason && mcp.status?.message == reason,
                   "Both automation clients must report the thermal stop reason")
    }

    private static func loginChangesOnlyReportProblems() throws {
        let environment = try SessionTestEnvironment()
        var status = SMAppService.Status.notRegistered
        var needsApproval = false
        var registrationFails = false
        environment.loginItem = LoginItemController(
            readStatus: { status },
            register: {
                if registrationFails { throw WakecupError(message: "Registration failed") }
                status = needsApproval ? .requiresApproval : .enabled
            },
            unregister: { status = .notRegistered }, openSettings: {}
        )
        let model = environment.model()
        model.setLoginEnabled(true)
        try expect(model.loginEnabled && model.message == nil, "Enabling login at startup must stay quiet")
        model.setLoginEnabled(false)
        try expect(!model.loginEnabled && model.message == nil, "Disabling login at startup must stay quiet")

        needsApproval = true
        model.setLoginEnabled(true)
        try expect(model.loginNeedsApproval && model.loginError == nil && model.message == nil,
                   "Pending approval must still tell the user what to do")
        status = .enabled
        model.refreshLoginState()
        try expect(model.loginEnabled && !model.loginNeedsApproval && model.message == nil,
                   "Approval must dismiss the hint without replacing it with a success message")

        registrationFails = true
        model.setLoginEnabled(false)
        model.setLoginEnabled(true)
        try expect(!model.loginEnabled && model.loginError?.message.key == "Could not change login at startup: %@",
                   "A registration failure must be recorded independently")
        let previous = model.loginError?.sequence
        model.setLoginEnabled(true)
        try expect(model.loginError?.sequence != previous, "A repeated failure is a new notice")
        registrationFails = false
        needsApproval = false
        model.setLoginEnabled(true)
        try expect(model.loginEnabled && model.loginError == nil, "A successful retry must clear its earlier error")

        model.message = "Wakecup stopped because the Mac is too hot."
        model.setLoginEnabled(false)
        try expect(model.message?.key == "Wakecup stopped because the Mac is too hot.",
                   "A successful login change must preserve unrelated session feedback")
        registrationFails = true
        model.setLoginEnabled(true)
        try expect(model.message?.key == "Wakecup stopped because the Mac is too hot." && model.loginError != nil,
                   "A failed login change must preserve the session result")
    }

    private static func disablingThermalStopRequiresConsent() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        try expect(model.thermalStopLevel == .critical && model.requiresThermalStopConfirmation,
                   "The default cutoff must stop at critical and require consent to disable")
        model.setThermalStopLevel(.disabled)
        try expect(model.thermalStopLevel == .critical, "A request without consent must leave the cutoff active")

        model.setThermalStopLevel(.disabled, confirmation: .once)
        try expect(model.thermalStopLevel == .disabled && model.requiresThermalStopConfirmation,
                   "Confirming once must disable the cutoff without suppressing the next warning")
        let reopened = environment.model()
        try expect(reopened.thermalStopLevel == .disabled && reopened.requiresThermalStopConfirmation,
                   "The confirmed setting must survive reopening")

        model.editClosedLid(false)
        environment.thermalState = .critical
        model.start()
        try expect(model.phase == .active && environment.assertionsActive,
                   "A confirmed disabled cutoff must let a session start in a hot environment")
        environment.checkTemperature()
        model.tick()
        try expect(model.phase == .active && environment.assertionsActive,
                   "The background temperature check must honor the disabled cutoff")
        model.setThermalStopLevel(.critical)
        model.tick()
        try expect(model.phase == .idle && !environment.assertionsActive,
                   "Re-enabling the cutoff in a hot environment must release sleep assertions")

        model.setThermalStopLevel(.disabled, confirmation: .remember)
        model.setThermalStopLevel(.critical)
        let remembered = environment.model()
        try expect(!remembered.requiresThermalStopConfirmation, "The checkbox must persist after confirmation")
        remembered.setThermalStopLevel(.disabled)
        try expect(remembered.thermalStopLevel == .disabled, "Remembered consent must allow a later selection")
    }

    private static func automationRemembersThermalConsent() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        var automation = AutomationController(model: model, defaults: environment.defaults)
        automation.mcpEnabled = true
        let probe = automation.receive(.init(request: .init(action: .status), viaMCP: true))
        let request = AutomationRequest(action: .setThermalStop, thermalStopLevel: .disabled)
        let warning = automation.receive(.init(request: request, viaMCP: true, mcpSession: probe.mcpSession))
        try expect(warning.outcome == .rejected && warning.code == "confirmation_required"
                   && warning.status?.thermalStopLevel == .critical && model.requiresThermalStopConfirmation,
                   "An unconfirmed MCP request must return the warning and leave the threshold unchanged")
        var confirmed = request
        confirmed.acceptThermalRisk = true
        let applied = automation.receive(.init(request: confirmed, viaMCP: true, mcpSession: probe.mcpSession))
        try expect(applied.outcome == .completed && !model.requiresThermalStopConfirmation,
                   "Confirmation must save the threshold and remember consent")
        let reopened = environment.model()
        automation = AutomationController(model: reopened, defaults: environment.defaults)
        _ = automation.receive(.init(request: .init(action: .setThermalStop, thermalStopLevel: .serious), viaMCP: false))
        let retry = automation.receive(.init(request: request, viaMCP: false))
        try expect(retry.outcome == .completed && retry.status?.thermalStopLevel == .disabled,
                   "CLI must use the same saved confirmation after relaunch and a threshold change")
    }

    private static func thermalChangeFailureIsScopedToItsAttempt() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.editClosedLid(true)
        model.start()
        try environment.publish(.active)
        model.tick()
        guard let files = environment.sessions.last else { throw WakecupError(message: "Missing test session files") }
        let control = try files.read("control.json", as: SessionControl.self)
        try files.write("Unreadable test control", to: "control.json")
        let automation = AutomationController(model: model, defaults: environment.defaults)
        automation.mcpEnabled = true
        let mcp = automation.receive(.init(request: .init(action: .status), viaMCP: true))
        let noticeKey = "Could not change the thermal cutoff."
        let request = AutomationRequest(action: .setThermalStop, thermalStopLevel: .disabled, acceptThermalRisk: true)
        var previousSequence = 0
        for viaMCP in [false, true] {
            let failed = automation.receive(.init(request: request, viaMCP: viaMCP, mcpSession: mcp.mcpSession))
            let notice = model.settingsNotice
            try expect(failed.outcome == .rejected && failed.message == noticeKey
                       && failed.status?.thermalStopLevel == .critical && !model.requiresThermalStopConfirmation,
                       "CLI and MCP must report the failure, keep the applied cutoff, and remember consent")
            try expect(notice?.message.key == noticeKey && (notice?.sequence ?? 0) > previousSequence
                       && model.settingsMessage == nil,
                       "Every failed thermal command must publish a fresh settings result without changing the panel draft")
            previousSequence = notice?.sequence ?? 0
        }

        try files.write(control, to: "control.json")
        let retry = AutomationRequest(action: .setThermalStop, thermalStopLevel: .disabled)
        let retried = automation.receive(.init(request: retry, viaMCP: true, mcpSession: mcp.mcpSession))
        try expect(retried.outcome == .completed && model.thermalStopLevel == .disabled
                   && model.settingsNotice == nil, "A confirmed retry must clear the earlier thermal error")

        try files.write("Unreadable test control", to: "control.json")
        model.selectThermalStopLevel(.critical) { _ in }
        model.applySettingsDraft()
        try expect(model.thermalStopLevel == .disabled && model.selectedThermalStopLevel == .critical
                   && model.settingsNotice?.message.key == noticeKey,
                   "Failed Apply must keep the draft and use the same settings result as CLI and MCP")
        try files.write(control, to: "control.json")
        model.setThermalStopLevel(.critical)
        try expect(model.thermalStopLevel == .critical && !model.hasSettingsDraft && model.settingsNotice == nil
                   && model.settingsMessage == nil, "A command that applies the failed draft must clear its error")

        model.editThreshold(0)
        let unrelatedSequence = model.settingsNotice?.sequence
        model.setThermalStopLevel(.serious)
        try expect(unrelatedSequence != nil && model.settingsNotice?.sequence == unrelatedSequence,
                   "A successful thermal command must preserve an unrelated settings result")
    }

    private static func latestSettingsOperationReplacesAPartialResult() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        let automation = AutomationController(model: model, defaults: environment.defaults)
        automation.mcpEnabled = true
        let statusRequest = AutomationRequest(action: .status)
        let session = automation.receive(.init(request: statusRequest, viaMCP: true)).mcpSession
        func status() -> AutomationStatus? {
            automation.receive(.init(request: statusRequest, viaMCP: false)).status
        }
        model.editClosedLid(true)
        model.start()
        try environment.publish(.active)
        model.tick()
        try expect(status()?.settingsOperation == nil, "A newly started session has no settings operation yet")

        model.editThreshold(35)
        model.selectThermalStopLevel(.serious) { _ in }
        model.applySettingsDraft()
        try expect(status()?.settingsOperation?.outcome == .pending, "Status must report Apply while the guardian is working")
        let busy = automation.receive(.init(request: .init(action: .setThermalStop, thermalStopLevel: .serious), viaMCP: false))
        try expect(busy.outcome == .rejected && busy.status?.settingsOperation?.outcome == .pending,
                   "A command refused while Apply is pending must preserve the operation in progress")

        guard let files = environment.sessions.last else { throw WakecupError(message: "Missing test session files") }
        let control = try files.read("control.json", as: SessionControl.self)
        guard let update = control.update else { throw WakecupError(message: "Missing test settings update") }
        try files.write("Unreadable test control", to: "control.json")
        try environment.publishSettings(revision: update.revision, mode: update.powerMode,
                                        threshold: update.threshold, deadline: update.deadline)
        model.tick()
        let partial = status()
        try expect(partial?.settingsOperation?.outcome == .partiallyApplied && partial?.settingsPartiallyApplied == true
                   && partial?.threshold == 35 && partial?.thermalStopLevel == .critical
                   && partial?.settingsOperation?.message?.contains("Could not change the thermal cutoff.") == true,
                   "The latest operation must describe the partial result alongside the actual settings")

        for invalid in [AutomationRequest(action: .configure),
                        .init(action: .configure, indefinite: false),
                        .init(action: .configure, indefinite: false, threshold: 50),
                        .init(action: .configure, seconds: 60, indefinite: true)] {
            for viaMCP in [false, true] {
                let reply = automation.receive(.init(request: invalid, viaMCP: viaMCP, mcpSession: session))
                try expect(reply.outcome == .rejected && reply.status?.settingsOperation?.outcome == .partiallyApplied
                           && reply.status?.settingsOperation?.message == partial?.settingsOperation?.message
                           && reply.status?.threshold == 35,
                           "Invalid configure arguments must preserve the last accepted result and applied settings")
            }
        }

        let warning = automation.receive(.init(request: .init(action: .setThermalStop, thermalStopLevel: .disabled),
                                                viaMCP: true, mcpSession: session))
        try expect(warning.code == "confirmation_required" && warning.status?.settingsOperation?.outcome == .partiallyApplied,
                   "A request for confirmation must preserve the last accepted operation")
        try files.write(control, to: "control.json")
        let retry = automation.receive(.init(request: .init(action: .setThermalStop, thermalStopLevel: .serious),
                                              viaMCP: true, mcpSession: session))
        let roundTrip = try AutomationJSON.decode(AutomationReply.self, from: AutomationJSON.encode(retry))
        let latest = status()
        try expect(roundTrip.outcome == .completed && roundTrip.status?.settingsOperation?.outcome == .completed
                   && latest?.settingsOperation?.outcome == .completed && latest?.settingsPartiallyApplied == false
                   && latest?.threshold == 35 && latest?.thermalStopLevel == .serious
                   && latest?.settingsOperation?.message == nil && latest?.message == nil,
                   "A successful MCP retry must replace the partial result for both MCP and CLI")
    }

    private static func idleConfigureReportsPartialApplication(viaMCP: Bool) throws {
        let environment = try SessionTestEnvironment()
        var operations = environment.operations
        var restore: ((Result<Bool, Error>) -> Void)?
        operations.enterBacklight = { _, complete in complete(.success(()), true) }
        operations.restoreBacklight = { _, complete in restore = complete }
        let model = SessionModel(defaults: environment.defaults, operations: operations, helper: isolatedHelper(environment.defaults))
        let control = AutomationController(model: model, defaults: environment.defaults)
        control.mcpEnabled = true
        let session = viaMCP ? control.receive(.init(request: .init(action: .status), viaMCP: true)).mcpSession : nil
        try expect(!viaMCP || session != nil, "MCP handshake must succeed")
        func command(_ request: AutomationRequest) -> AutomationReply {
            control.receive(.init(request: request, viaMCP: viaMCP, mcpSession: session))
        }

        try model.setDisplayShortcut(.init(keyCode: 120, modifiers: DisplayShortcut.control))
        let started = command(.init(action: .start, seconds: 90, closedLid: false, display: .backlightOff))
        try expect(started.outcome == .completed, "start must succeed")
        environment.time += 10
        model.tick()
        try expect(model.isBacklightOff, "backlight must turn off")
        _ = command(.init(action: .stop))
        try expect(restore != nil, "stopping must request restoration")
        let failure = WakecupError(message: "Brightness restoration refused.")
        restore?(.failure(failure))
        restore = nil
        try expect(model.needsBrightnessRecovery && model.phase == .idle, "stop must leave idle model with brightness recovery")
        let configured = command(.init(action: .configure, threshold: 35, display: .keepOn))
        try expect(configured.outcome == .pending && restore != nil && configured.status?.threshold == 35,
                   "The battery threshold must apply before asynchronous brightness recovery")
        restore?(.failure(failure))
        let after = command(.init(action: .status)).status
        try expect(after?.settingsOperation?.outcome == .partiallyApplied && after?.threshold == 35
                   && after?.display == .backlightOff && after?.backlightOff == true,
                   "Idle configuration must report a partial result when only the battery threshold changes")

        let displayOnly = command(.init(action: .configure, threshold: 35, display: .keepOn))
        try expect(displayOnly.outcome == .pending, "Brightness recovery can be retried")
        restore?(.failure(failure))
        try expect(command(.init(action: .status)).status?.settingsOperation?.outcome == .rejected,
                   "A failed display change alone must still report a rejection")
    }

    private static func rejectedStartPreservesLastSettingsResult(viaMCP: Bool) throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        let control = AutomationController(model: model, defaults: environment.defaults)
        control.mcpEnabled = true
        let session = viaMCP ? control.receive(.init(request: .init(action: .status), viaMCP: true)).mcpSession : nil
        try expect(!viaMCP || session != nil, "MCP handshake must succeed")
        func command(_ request: AutomationRequest) -> AutomationReply {
            control.receive(.init(request: request, viaMCP: viaMCP, mcpSession: session))
        }

        let configured = command(.init(action: .configure, threshold: 35))
        let declined = command(.init(action: .start, until: model.currentDate.addingTimeInterval(-30), closedLid: false))
        let after = command(.init(action: .status)).status
        try expect(configured.status?.settingsOperation?.outcome == .completed
                   && declined.outcome == .rejected && model.phase == .failed
                   && after?.settingsOperation?.outcome == .completed && after?.threshold == 35,
                   "A rejected start must keep the previous settings result")
        let started = command(.init(action: .start, seconds: 60, closedLid: false))
        try expect(started.outcome == .completed && started.status?.settingsOperation == nil,
                   "A newly active session must clear the previous settings result")
        _ = command(.init(action: .stop))
    }

    private static func thermalDraftUsesTheGeneralApplyAndCancel() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.editClosedLid(false)
        model.start()
        model.editThreshold(30)
        model.selectThermalStopLevel(.serious) { _ in }
        try expect(model.selectedThermalStopLevel == .serious && model.thermalStopLevel == .critical
                   && model.hasSettingsDraft, "Thermal selection must join the draft")
        model.selectThermalStopLevel(.disabled) { $0(nil) }
        try expect(model.selectedThermalStopLevel == .serious && model.selectedThreshold == 30
                   && model.requiresThermalStopConfirmation, "Cancelling the warning must preserve both existing drafts")
        model.selectThermalStopLevel(.disabled) { $0(.once) }
        try expect(model.selectedThermalStopLevel == .disabled && model.thermalStopLevel == .critical
                   && model.requiresThermalStopConfirmation, "One-use consent must belong to the draft")
        model.discardSettingsDraft()
        try expect(model.selectedThermalStopLevel == .critical && model.selectedThreshold == 20
                   && model.requiresThermalStopConfirmation, "Cancelling the common draft must restore both selections")
        model.selectThermalStopLevel(.disabled) { $0(.once) }
        model.applySettingsDraft()
        try expect(model.thermalStopLevel == .disabled && model.requiresThermalStopConfirmation,
                   "Apply must honor one-use consent without saving it")
        model.selectThermalStopLevel(.critical) { _ in }
        model.applySettingsDraft()
        var pendingConsent: ((ThermalStopConfirmation?) -> Void)?
        model.selectThermalStopLevel(.disabled) { pendingConsent = $0 }
        try expect(pendingConsent != nil, "The warning must wait for a decision")
        model.stop()
        pendingConsent?(.once)
        try expect(model.thermalStopLevel == .critical && !model.hasSettingsDraft,
                   "A late confirmation must not change the cutoff after the session ends")
        model.start()
        let resumedDeadline = model.deadline
        model.selectThermalStopLevel(.disabled) { $0(.remember) }
        try expect(!model.requiresThermalStopConfirmation && model.thermalStopLevel == .critical,
                   "The checkbox must persist immediately while the active threshold is unchanged")
        model.discardSettingsDraft()
        try expect(!model.requiresThermalStopConfirmation && model.thermalStopLevel == .critical,
                   "Discarding a draft must keep remembered consent")
        model.editThreshold(35)
        model.selectThermalStopLevel(.disabled) { _ in }
        model.applySettingsDraft()
        try expect(model.thermalStopLevel == .disabled && model.threshold == 35 && model.deadline == resumedDeadline
                   && !model.hasSettingsDraft, "One Apply must commit the threshold and other changes")
    }

    private static func pendingApplyProtectsTheThermalCutoffFromAutomation() throws {
        for viaMCP in [false, true] {
            let environment = try SessionTestEnvironment()
            let model = environment.model()
            let automation = AutomationController(model: model, defaults: environment.defaults)
            automation.mcpEnabled = true
            let session = automation.receive(.init(request: .init(action: .status), viaMCP: true)).mcpSession
            func command(_ request: AutomationRequest) -> AutomationReply {
                automation.receive(.init(request: request, viaMCP: viaMCP, mcpSession: viaMCP ? session : nil))
            }
            model.editClosedLid(true)
            model.start()
            try environment.publish(.active)
            model.tick()
            model.editThreshold(30)
            model.selectThermalStopLevel(.serious) { _ in }
            model.applySettingsDraft()
            let files = environment.sessions.last!
            let update = try files.read("control.json", as: SessionControl.self).update!
            let busy = command(.init(action: .setThermalStop, thermalStopLevel: .disabled, acceptThermalRisk: true))
            try expect(busy.outcome == .rejected && busy.status?.settingsApplying == true
                       && busy.status?.thermalStopLevel == .critical && !model.requiresThermalStopConfirmation,
                       "A competing thermal command must preserve the cutoff while recording explicit consent")
            try expect(command(.init(action: .status)).outcome == .completed,
                       "Status must respond during the pending settings change")
            try environment.publishSettings(revision: update.revision, mode: .battery, threshold: 30, deadline: 4_600)
            model.tick()
            let retry = command(.init(action: .setThermalStop, thermalStopLevel: .disabled))
            try expect(retry.outcome == .completed && retry.status?.thermalStopLevel == .disabled,
                       "The retry must be applied after the pending draft, with saved consent")
        }
    }

    private static func remoteThermalWritesFollowSettingsAdmission() throws {
        for viaMCP in [false, true] {
            let environment = try SessionTestEnvironment()
            let model = environment.model()
            let automation = AutomationController(model: model, defaults: environment.defaults)
            automation.mcpEnabled = true
            let session = automation.receive(.init(request: .init(action: .status), viaMCP: true)).mcpSession
            func command(_ request: AutomationRequest) -> AutomationReply {
                automation.receive(.init(request: request, viaMCP: viaMCP, mcpSession: viaMCP ? session : nil))
            }
            let disable = AutomationRequest(action: .setThermalStop, thermalStopLevel: .disabled)
            var confirmed = disable
            confirmed.acceptThermalRisk = true

            model.editClosedLid(true)
            model.start()
            let authorizing = command(confirmed)
            try expect(model.phase == .authorizing && authorizing.outcome == .rejected
                       && model.thermalStopLevel == .critical && !model.requiresThermalStopConfirmation,
                       "An authorizing session must reject thermal writes while remembering explicit consent")
            try environment.publish(.active)
            model.tick()
            model.editThreshold(30)
            model.applySettingsDraft()
            let files = environment.sessions.last!
            let update = try files.read("control.json", as: SessionControl.self).update!
            let applying = command(disable)
            try expect(applying.outcome == .rejected && applying.status?.settingsApplying == true
                       && model.thermalStopLevel == .critical,
                       "An unrelated pending Apply must still block a remote thermal write")
            try environment.publishSettings(revision: update.revision, mode: .battery, threshold: 30, deadline: 4_600)
            model.tick()
            let applied = command(disable)
            try expect(applied.outcome == .completed && applied.status?.thermalStopLevel == .disabled
                       && !model.hasSettingsDraft,
                       "An admitted thermal command must apply immediately using the saved consent")

            _ = command(.init(action: .stop))
            let stopping = command(.init(action: .setThermalStop, thermalStopLevel: .serious))
            try expect(model.phase == .stopping && stopping.outcome == .rejected
                       && model.thermalStopLevel == .disabled,
                       "Stopping must reject a new thermal preference")
            try environment.publish(.stopped, restored: true)
            model.tick()
            try expect(command(.init(action: .setThermalStop, thermalStopLevel: .serious)).outcome == .completed
                       && model.thermalStopLevel == .serious, "The thermal preference can change once Wakecup stops")
        }
    }

    private static func remoteThermalWriteChecksTheCurrentDeadline() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        let automation = AutomationController(model: model, defaults: environment.defaults)
        _ = automation.receive(.init(request: .init(action: .start, seconds: 60, closedLid: false), viaMCP: false))
        environment.time += 60
        let result = automation.receive(.init(request: .init(action: .setThermalStop, thermalStopLevel: .serious), viaMCP: false))
        try expect(result.outcome == .rejected && result.status?.phase == "idle" && model.thermalStopLevel == .critical,
                   "A write to the expired session must finish the timer without changing the cutoff")
    }

    private static func remoteThermalWriteInvalidatesPendingConfirmation() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        let automation = AutomationController(model: model, defaults: environment.defaults)
        model.editClosedLid(false)
        model.start()
        model.selectThermalStopLevel(.serious) { _ in }
        var respond: ((ThermalStopConfirmation?) -> Void)?
        model.selectThermalStopLevel(.disabled) { respond = $0 }
        let applied = automation.receive(.init(request: .init(action: .setThermalStop, thermalStopLevel: .serious), viaMCP: false))
        try expect(respond != nil && applied.outcome == .completed && model.selectedThermalStopLevel == .serious,
                   "The remote write must commit the local thermal draft without changing the visible selection")

        respond?(.remember)
        try expect(model.thermalStopLevel == .serious && !model.hasSettingsDraft && model.requiresThermalStopConfirmation,
                   "A superseded confirmation must neither recreate the draft nor remember consent")
    }

    private static func pendingLidRestartProtectsTheThermalCutoffFromAutomation() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        let automation = AutomationController(model: model, defaults: environment.defaults)
        model.editClosedLid(false)
        model.start()
        model.editClosedLid(true)
        model.selectThermalStopLevel(.serious) { _ in }
        model.applySettingsDraft()
        let busy = automation.receive(.init(request: .init(action: .setThermalStop, thermalStopLevel: .critical), viaMCP: false))
        try expect(model.isRestarting && busy.outcome == .rejected && busy.status?.phase == "restarting",
                   "Even a write matching the old value must wait for the lid restart")
        let stop = automation.receive(.init(request: .init(action: .stop), viaMCP: false))
        try expect(stop.outcome == .pending && model.phase == .stopping,
                   "Stop must remain available during a lid restart")
        try environment.publish(.stopped, restored: true)
        model.tick()
        try expect(model.phase == .idle && model.thermalStopLevel == .critical,
                   "A cancelled lid restart must not apply its thermal draft")
    }

    private static func cancellingSettingsInvalidatesPendingThermalConfirmation() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.editClosedLid(false)
        model.start()
        model.editThreshold(30)
        var respond: ((ThermalStopConfirmation?) -> Void)?
        model.selectThermalStopLevel(.disabled) { respond = $0 }
        model.discardSettingsDraft()
        respond?(.remember)
        try expect(!model.hasSettingsDraft && model.selectedThermalStopLevel == .critical && model.requiresThermalStopConfirmation,
                   "Late confirmation must not recreate or remember the discarded selection")
    }

    private static func finishingSessionRetainsInterruptedThermalResult() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.editClosedLid(false)
        model.start()
        model.editThreshold(45)
        model.selectThermalStopLevel(.serious) { _ in }
        environment.power = PowerState(onAC: false, percent: 40)
        model.applySettingsDraft()
        let result = model.sessionNotice?.message.text(using: { $0 }) ?? ""
        let automation = AutomationController(model: model, defaults: environment.defaults)
        let status = automation.receive(.init(request: .init(action: .status), viaMCP: false)).status
        try expect(model.phase == .idle && model.thermalStopLevel == .critical && model.threshold == 45
                   && status?.settingsOperation?.outcome == .partiallyApplied && result.contains("battery reached")
                   && result.contains("Wakecup stopped before the thermal cutoff could change."),
                   "The stop notification must retain the interrupted thermal change")
    }

    private static func restoringSleepRetainsInterruptedThermalResult() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        let automation = AutomationController(model: model, defaults: environment.defaults)
        automation.mcpEnabled = true
        let request = AutomationRequest(action: .status)
        let session = automation.receive(.init(request: request, viaMCP: true)).mcpSession
        model.editClosedLid(true)
        model.start()
        try environment.publish(.active)
        model.tick()
        model.editThreshold(45)
        model.selectThermalStopLevel(.serious) { _ in }
        model.applySettingsDraft()
        let files = environment.sessions.last!
        let update = try files.read("control.json", as: SessionControl.self).update!
        var status = SessionStatus(phase: .restoring, helperPID: 4242, phaseChangedAt: environment.time,
            ownsSleepChange: true, sleepRestored: false, settingsRevision: update.revision,
            powerMode: .battery, threshold: 45)
        let reason = "заряд достиг порога 45%"
        status.setTermination(.init(code: .powerRestriction, text: reason))
        try files.write(status, to: "status.json")
        model.tick()
        let pending = automation.receive(.init(request: request, viaMCP: false)).status
        try expect(model.phase == .stopping && pending?.settingsPartiallyApplied == true
                   && pending?.message == "Returning control to macOS…",
                   "Status must retain partial application while the guardian is still restoring sleep")
        status.phase = .stopped
        status.sleepRestored = true
        try files.write(status, to: "status.json")
        model.tick()
        let result = model.sessionNotice?.message.text(using: { $0 }) ?? ""
        let cli = automation.receive(.init(request: request, viaMCP: false)).status
        let mcp = automation.receive(.init(request: request, viaMCP: true, mcpSession: session)).status
        try expect(model.phase == .idle && model.thermalStopLevel == .critical && model.settingsNotice == nil
                   && result.contains("battery reached the 45% threshold")
                   && result.components(separatedBy: "Wakecup stopped before the thermal cutoff could change.").count == 2,
                   "The panel must retain one stop notice with the interrupted thermal change after restoration")
        try expect(cli?.settingsPartiallyApplied == true && mcp?.settingsPartiallyApplied == true
                   && cli?.message == result && mcp?.message == result
                   && cli?.sessionMessage?.contains("battery reached the 45% threshold") == true
                   && cli?.settingsOperation?.message == "Wakecup stopped before the thermal cutoff could change.",
                   "Both automation clients must report the same stop reason and partial change as the panel")

        let stopNoticeSequence = model.sessionNotice?.sequence
        let updated = automation.receive(.init(request: .init(action: .setThermalStop, thermalStopLevel: .serious),
                                                viaMCP: false)).status
        try expect(updated?.settingsOperation?.outcome == .completed && updated?.settingsPartiallyApplied == false
                   && updated?.sessionMessage?.contains("battery reached the 45% threshold") == true
                   && updated?.message == updated?.sessionMessage
                   && updated?.message?.contains("before the thermal cutoff could change") == false,
                   "A later successful operation must replace the settings error and keep the actual stop reason")
        let statusAfterRetry = model.sessionNotice
        try expect(statusAfterRetry?.message.text(using: { $0 }) == updated?.sessionMessage
                   && statusAfterRetry?.sequence == stopNoticeSequence,
                   "The panel must remove the stale settings error without showing the stop notice again")
    }

    private static func updateInstallationRequiresAnIdleSession() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.editClosedLid(false)
        model.start()
        try expect(model.phase == .active && model.updateInstallationBlock == .session
                   && !model.beginUpdateInstallation(), "Installation must explain and respect the active session")
        model.stop()
        try expect(model.updateInstallationBlock == nil
                   && model.beginUpdateInstallation() && !model.beginUpdateInstallation(),
                   "Only one installation may reserve the idle app")
        model.start()
        try expect(model.phase == .idle, "A session cannot start while the app is being replaced")
        model.endUpdateInstallation()
        model.start()
        try expect(model.phase == .active, "An aborted installation must allow sessions again")
    }

    private static func timerPreferencesAndNotifications() throws {
        let env = try SessionTestEnvironment()
        let defaults = env.defaults
        let preferences = TimerPreferences(defaults: defaults)
        try expect(preferences.format == .compact && preferences.reminderMinutes == 0, "Notifications must be opt-in")
        defaults.set(false, forKey: "showRemaining")
        let migrated = TimerPreferences(defaults: defaults)
        try expect(migrated.format == .compact, "An old visibility preference must not hide the timer")
        migrated.format = .full
        defaults.set(10, forKey: "reminderMinutes")
        let model = env.model()
        try expect(model.timerPreferences.format == .full, "The selected format must persist")
        var events = [SessionReminder.Event]()
        model.onReminderEvent = { events.append($0) }
        model.showInMenuBar = false
        model.editClosedLid(false)
        model.selectEndTimePreset(60)
        model.start()
        try expect(events.isEmpty, "Do not alert at start")
        env.time = 4_001
        model.tick()
        guard case .submit(let id) = events.last else { throw WakecupError(message: "Missing reminder with hidden icon") }
        model.tick()
        try expect(!model.extendFromReminder(id) && events.count == 1,
                   "A pending submission cannot extend the timer or submit twice")
        try expect(model.completeReminderSubmission(id, accepted: true), "The current request must be accepted")
        model.tick()
        try expect(events.count == 1 && !model.extendFromReminder(UUID()), "No duplicates or stale actions")
        model.selectEndTimePreset(180)
        try expect(model.extendFromReminder(id), "A reminder must still work with an unapplied timer extension")
        model.tick()
        try expect(model.deadline == 8_200 && events == [.submit(id), .withdraw(id)] && !model.extendFromReminder(id),
                   "Extend once, retire the old notification and rearm for the new deadline")
        try expect(model.durationEditDirty && model.selectedEndDate == model.endDate?.addingTimeInterval(10_800),
                   "Keep the proposed three hours relative to the extended timer until Apply")
        model.discardSettingsDraft()
        try expect(model.deadline == 8_200, "Cancel must preserve the extension from the notification")
        env.time = 7_600
        model.tick()
        guard case .submit(let second) = events.last else { throw WakecupError(message: "Did not rearm") }
        try expect(model.completeReminderSubmission(second, accepted: true), "New deadlines get a new reminder")
        model.stop()
        try expect(events.last == .withdraw(second) && !model.extendFromReminder(second), "A stopped timer must stay stopped")
        var reminder = SessionReminder()
        try expect(reminder.update(deadline: nil, now: 0, minutes: 10) == nil
            && reminder.update(deadline: 600, now: 0, minutes: 10) == nil
            && reminder.update(deadline: 600, now: 1, minutes: 10) == nil, "Short and indefinite sessions stay quiet")
        try expect(reminder.update(deadline: 700, now: 1, minutes: 10) == nil
            && reminder.update(deadline: 700, now: 101, minutes: 0) == nil, "Switching off cancels an armed reminder")
        print("PASS: reminder delivery, extension, expiry and countdown preferences")
    }

    private static func reminderExtensionFeedback() throws {
        enum Reply: CaseIterable { case accepted, rejected, expired, timeout, unreadable, thermal }
        for reply in Reply.allCases {
            let env = try SessionTestEnvironment()
            env.defaults.set(10, forKey: "reminderMinutes")
            let model = env.model()
            var event: SessionReminder.Event?
            model.onReminderEvent = { event = $0 }
            var shown: [String?] = []
            model.showRequested = { [weak model] in
                shown.append(model?.settingsNotice?.message.key ?? model?.sessionNotice?.message.key)
            }
            model.start()
            try env.publish(.active)
            model.tick()
            env.time = 4_000
            try env.publish(.active)
            model.tick()
            guard case .submit(let id) = event else { throw WakecupError(message: "Missing reminder") }
            try expect(model.completeReminderSubmission(id, accepted: true), "System accepted the reminder")
            if reply == .expired { env.time = 4_599.9 }
            try expect(model.extendFromReminder(id) && model.settingsApplying && shown.isEmpty,
                       "Wait for the guardian before reporting an extension failure")
            switch reply {
            case .accepted:
                try env.publishSettings(revision: 1, mode: .battery, threshold: 20, deadline: 8_200)
                model.tick()
                try expect(model.deadline == 8_200 && shown.isEmpty, "A confirmed extension must stay quiet")
                model.editThreshold(35)
                model.applySettingsDraft()
                try env.publishSettings(revision: 2, mode: .battery, threshold: 20, deadline: 8_200, error: "Rejected")
                model.tick()
                try expect(model.settingsMessage != nil && shown.isEmpty, "An unrelated failure must not reopen the panel")
                continue
            case .rejected:
                try env.publishSettings(revision: 1, mode: .battery, threshold: 20, deadline: 4_600, error: "Rejected")
            case .expired:
                env.time = 4_600
                var status = SessionStatus(phase: .stopped)
                status.setTermination(.expired)
                try env.sessions.last!.write(status, to: "status.json")
            case .timeout:
                env.time += 9
                try env.publish(.active)
                model.tick()
                try expect(model.phase == .stopping, "An unconfirmed extension must stop safely")
                try env.publish(.stopped, restored: true)
            case .unreadable:
                try env.publish(.unknown)
            case .thermal:
                var status = SessionStatus(phase: .stopped, sleepRestored: true)
                status.setTermination(.thermal)
                try env.sessions.last!.write(status, to: "status.json")
            }
            model.tick()
            model.tick()
            guard case .rejected(let issue) = model.settingsResult else { throw WakecupError(message: "Missing rejection") }
            try expect(shown == [issue.key], "Show the reason once when an extension fails: \(reply)")
            if reply == .expired {
                try expect(issue.key == "The timer ended before Wakecup could extend the session.",
                           "Do not claim the old settings are still active after expiry")
            } else if reply == .timeout {
                try expect(issue.key == "Wakecup could not confirm the extension and stopped the session.",
                           "Explain why the timer stopped after an unconfirmed extension")
            } else if reply == .thermal {
                try expect(model.message?.cause == .thermalStop && model.settingsNotice == nil,
                           "Show only the thermal stop reason if it interrupted the extension")
            }
        }
    }

    private static func extensionPreservesPreset() throws {
        for fromReminder in [true, false] {
            let env = try SessionTestEnvironment()
            env.defaults.set(10, forKey: "reminderMinutes")
            let model = env.model()
            var event: SessionReminder.Event?
            model.onReminderEvent = { event = $0 }
            model.editClosedLid(false)
            model.start()
            env.time = 4_000
            model.tick()
            if fromReminder {
                guard case .submit(let id) = event else { throw WakecupError(message: "Missing reminder") }
                try expect(model.completeReminderSubmission(id, accepted: true) && model.extendFromReminder(id),
                           "The notification must extend the timer")
            } else {
                model.selectEndTimePreset(60)
                model.applySettingsDraft()
            }
            try expect(model.deadline == 8_200, "Both actions must add an hour to the running timer")
            model.stop()
            env.time = 8_170
            model.tick()
            try expect(model.selectedEndTimePreset == .oneHour && (try model.selectedDuration()) == 3_600,
                       "The next start must offer a full hour rather than the previous deadline")
            model.start()
            try expect(model.remaining == 3_600, "Restarting must not inherit the 30 seconds left on the old timer")
            model.stop()
        }
    }

    private static func rejectedAndStaleReminders() throws {
        let env = try SessionTestEnvironment()
        env.defaults.set(10, forKey: "reminderMinutes")
        let model = env.model()
        var events = [SessionReminder.Event]()
        model.onReminderEvent = { events.append($0) }
        model.editClosedLid(false)
        model.start()
        env.time = 4_000
        model.tick()
        guard case .submit(let first) = events.last else { throw WakecupError(message: "Missing reminder") }
        try expect(model.completeReminderSubmission(first, accepted: false),
                   "A failed submission must finish the current request")
        model.tick()
        try expect(!model.extendFromReminder(first) && events.count == 1 && model.deadline == 4_600,
                   "A rejected request must neither retry on every tick nor affect the timer")
        model.selectEndTimePreset(60)
        model.applySettingsDraft()
        try expect(events.count == 1, "A new deadline must rearm without sending immediately")
        env.time = 7_600
        model.tick()
        guard case .submit(let second) = events.last, second != first else { throw WakecupError(message: "Missing next reminder") }
        model.selectEndTimePreset(60)
        model.applySettingsDraft()
        try expect(!model.completeReminderSubmission(second, accepted: true) && !model.extendFromReminder(second),
                   "An obsolete success must be withdrawn and cannot act on a different deadline")
        env.time = 11_200
        model.tick()
        guard case .submit(let third) = events.last, third != second else { throw WakecupError(message: "Missing third reminder") }
        model.stop()
        try expect(!model.completeReminderSubmission(third, accepted: false),
                   "A late failure must not replace the session's stop reason")
    }

    private static func discardIdleEditPreservesTime() throws {
        for minutes in [180, 0] {
            let env = try SessionTestEnvironment()
            let model = env.model()
            model.editClosedLid(false)
            model.selectEndTimePreset(minutes)
            let selected = model.selectedEndDate
            model.setEndTimeInputInvalid(true)
            env.time += 60
            model.discardSettingsDraft()
            try expect(model.durationInputIsValid && model.selectedEndDate == selected,
                       "Dismissing incomplete input must preserve the idle preset and its exact endpoint")
            model.start()
            try expect(model.deadline == (minutes == 0 ? nil : 11_800), "Start must use the visible idle choice")
            model.stop()
        }
    }

    private static func rejectedHandoffClearsEdits() throws {
        let env = try SessionTestEnvironment()
        let model = env.model()
        model.editClosedLid(false)
        model.start()
        model.editClosedLid(true)
        model.editThreshold(50)
        model.selectEndTimePreset(180)
        env.thermalState = .critical
        model.applySettingsDraft()
        try expect(model.phase == .failed && !model.hasSettingsDraft && !model.selectedClosedLid
                   && model.selectedThreshold == 20 && model.selectedEndTimePreset == .oneHour,
                   "Heat detected during handoff must discard every uncommitted setting")
        env.thermalState = .nominal
        model.start()
        try expect(model.phase == .active && !model.closedLid && model.threshold == 20 && model.remaining == 3600,
                   "The following start must use the settings shown after a failed handoff")
        model.stop()
    }

    private static func reminderSeesConfirmedDeadline() throws {
        let env = try SessionTestEnvironment()
        env.defaults.set(10, forKey: "reminderMinutes")
        let model = env.model()
        var events = [SessionReminder.Event]()
        model.onReminderEvent = { events.append($0) }
        model.start()
        try env.publish(.active, deadline: 1_601)
        model.tick()
        model.selectEndDate(model.currentDate.addingTimeInterval(3600))
        model.selectDisplayMode(.keepOn)
        model.applySettingsDraft()
        env.time += 1
        try env.publishSettings(revision: 1, mode: .battery, threshold: 20, deadline: 4_600)
        model.tick()
        try expect(model.deadline == 4_600 && model.displayMode == .keepOn && events.isEmpty,
                   "A timer and display acknowledgement must never deliver a reminder for the old deadline")
        model.stop()
    }

    private static func externalTimerChangeDuringEdit() throws {
        let env = try SessionTestEnvironment()
        let model = env.model()
        let controller = AutomationController(model: model, defaults: env.defaults)
        model.editClosedLid(false)
        model.start()
        model.selectEndTimePreset(60)
        let adjusted = controller.receive(.init(request: .init(action: .adjust, seconds: 7200), viaMCP: false))
        try expect(adjusted.outcome == .completed && model.remaining == 10800
            && model.selectedEndDate == model.endDate?.addingTimeInterval(3600),
            "An extension must follow the deadline confirmed by automation")
        model.applySettingsDraft()
        try expect(model.remaining == 14400, "Apply must extend the new deadline, never shorten it")
        let fixed = model.currentDate.addingTimeInterval(20000)
        model.selectEndDate(fixed)
        _ = controller.receive(.init(request: .init(action: .adjust, seconds: 600), viaMCP: false))
        try expect(model.selectedEndDate == fixed, "Automation must preserve an explicitly entered clock time")
        model.selectEndTimePreset(180)
        model.discardSettingsDraft()
        env.thermalState = .critical
        _ = controller.receive(.init(request: .init(action: .configure, closedLid: true), viaMCP: false))
        try expect(model.phase == .failed && model.selectedEndTimePreset != .threeHours,
            "An interrupted handoff must not reinstate a discarded extension")
    }

    private static func activePresetsExtendAppliedEnd() throws {
        let env = try SessionTestEnvironment()
        let model = env.model()
        model.editClosedLid(false)
        model.start()
        env.time += 1200
        model.tick()
        model.selectEndTimePreset(60)
        try expect(model.deadline == 4600 && model.selectedEndDate == model.endDate?.addingTimeInterval(3600),
                   "The plus preset must preview an extension of the current endpoint")
        model.selectEndTimePreset(180)
        try expect(model.selectedEndDate == model.endDate?.addingTimeInterval(10800),
                   "Selecting a different segment must replace the proposed extension")
        model.discardSettingsDraft()
        try expect(model.selectedEndDate == model.endDate && !model.hasSettingsDraft, "Cancel must preserve the timer")
        model.selectEndTimePreset(60)
        env.time += 30
        model.applySettingsDraft()
        try expect(model.deadline == 8200, "Delaying Apply must not shift the proposed endpoint")
        model.selectEndTimePreset(0)
        model.applySettingsDraft()
        model.selectEndTimePreset(60)
        model.applySettingsDraft()
        try expect(model.remaining == 3600, "An unlimited session must accept a finite preset from now")
        model.stop()
    }

    private static func run() throws {
        try extensionPreservesPreset()
        try reminderExtensionFeedback()
        try discardIdleEditPreservesTime()
        try rejectedHandoffClearsEdits()
        try reminderSeesConfirmedDeadline()
        try activePresetsExtendAppliedEnd()
        try externalTimerChangeDuringEdit()
        try timerPreferencesAndNotifications()
        try rejectedAndStaleReminders()
        try idleConfigureReportsPartialApplication(viaMCP: false)
        try idleConfigureReportsPartialApplication(viaMCP: true)
        try rejectedStartPreservesLastSettingsResult(viaMCP: false)
        try rejectedStartPreservesLastSettingsResult(viaMCP: true)
        try updateInstallationRequiresAnIdleSession()
        try remoteThermalWritesFollowSettingsAdmission()
        try remoteThermalWriteChecksTheCurrentDeadline()
        try remoteThermalWriteInvalidatesPendingConfirmation()
        try pendingApplyProtectsTheThermalCutoffFromAutomation()
        try pendingLidRestartProtectsTheThermalCutoffFromAutomation()
        try restoringSleepRetainsInterruptedThermalResult()
        try cancellingSettingsInvalidatesPendingThermalConfirmation()
        try finishingSessionRetainsInterruptedThermalResult()
        try thermalDraftUsesTheGeneralApplyAndCancel()
        try thermalChangeFailureIsScopedToItsAttempt()
        try latestSettingsOperationReplacesAPartialResult()
        try automationRemembersThermalConsent()
        try loginChangesOnlyReportProblems()
        try disablingThermalStopRequiresConsent()
        let suite = "WakecupModelTest-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let helper = isolatedHelper(defaults)
        guard !helper.selected, !helper.usesHelper else { throw WakecupError(message: "Helper installation must be opt-in") }
        helper.select(true)
        guard !helper.selected else { throw WakecupError(message: "An absent helper cannot be selected") }
        let quitting = try SessionTestEnvironment()
        let quittingModel = quitting.model()
        quittingModel.editClosedLid(false)
        quittingModel.start()
        var quitRequests = 0
        var cleanedUpAtExit = false
        quittingModel.quitRequested = { [weak quittingModel] in
            quitRequests += 1
            cleanedUpAtExit = !quitting.assertionsActive && quittingModel?.phase == .idle
        }
        quittingModel.quit()
        guard quitRequests == 1, cleanedUpAtExit else {
            throw WakecupError(message: "Quit must clean up the model and request application exit without terminating the test process")
        }
        let environment = try SessionTestEnvironment()
        let savedOptions = SessionModel(defaults: defaults, operations: environment.operations, helper: isolatedHelper(defaults))
        savedOptions.selectEndTimePreset(180)
        let reopened = SessionModel(defaults: defaults, operations: environment.operations, helper: isolatedHelper(defaults))
        try expect(try reopened.selectedDuration() == 10_800, "The current three-hour preset must persist")
        reopened.selectEndTimePreset(0)
        let unlimited = SessionModel(defaults: defaults, operations: environment.operations, helper: isolatedHelper(defaults))
        try expect(try unlimited.selectedDuration() == nil, "The current indefinite choice must persist")
        let config = SessionConfiguration(id: UUID().uuidString, parentPID: getpid(), duration: 60,
            powerMode: .battery, threshold: 10, closedLid: true, keepDisplayOn: false)
        let files = try SessionFiles.create(at: directory, configuration: config)
        var status = SessionStatus(phase: .active, helperPID: getpid(), phaseChangedAt: environment.time,
            ownsSleepChange: true, sleepRestored: false)
        try files.write(status, to: "status.json")
        defaults.set(directory.path, forKey: "lastSession")
        let model = SessionModel(defaults: defaults, operations: environment.operations, helper: isolatedHelper(defaults))
        guard model.phase == .stopping else { throw WakecupError(message: "Live previous helper was not asked to stop") }
        status.phaseChangedAt = environment.time - 20
        try files.write(status, to: "status.json")
        model.tick()
        guard model.phase == .failed, model.needsRecovery else {
            throw WakecupError(message: "Helper timeout did not require recovery")
        }
        guard model.canSelectHelperMode, !model.canChangeHelper else {
            throw WakecupError(message: "Recovery must allow selecting password mode while blocking helper installation/removal")
        }
        status.phase = .stopped
        status.sleepRestored = true
        status.reason = "остановлено"
        try files.write(status, to: "status.json")
        model.tick()
        guard model.phase == .idle, !model.needsRecovery else {
            throw WakecupError(message: "Late helper restoration left recovery stuck")
        }
        print("PASS: helper timeout followed by late restoration clears recovery without authorization")
        try restartUsesRestoredDisplayMode()
        try coordinatedSettings()
        try helperReadinessGate()
        try helperStatusDoesNotRestartCheck()
        try thermalStopCancelsLidRestart()
        try thermalStopWhileMainIsBlocked()
        try thermalStopReportsCurrentReason()
        try lifecycleTests()
        try automationUsesAppliedSettings()
        try automationReportsActualOutcomes()
        try automationRejectsHelperChangesDuringSession()
        try automationIsolatesDisplayOutcomes()
        try automationReportsDisplayChangeAfterStop()
    }
}

private func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try condition() else { throw WakecupError(message: message) }
}

// System effects are faked; the model still reads/writes the real private IPC files.
private final class SessionTestEnvironment {
    let suite = "WakecupLifecycleTest-" + UUID().uuidString
    let defaults: UserDefaults
    let root: URL
    var time: TimeInterval = 1_000
    private let wallStart = Date(timeIntervalSince1970: 1_794_309_600)
    var power: PowerState? = PowerState(onAC: true, percent: 80)
    var thermalState: ProcessInfo.ThermalState = .nominal
    var checkTemperature: () -> Void = {}
    var disabled = false
    var lidIsClosed: Bool? = false
    var guardianRunning = false
    var assertionStops = 0
    var onAssertionsStopped: (() -> Void)?
    var assertionDisplays: [Bool] = []
    var assertionsActive = false
    var assertionFailure: Error?
    var installedHelper = false
    var helperRequests: [(path: String, restoreOnly: Bool)] = []
    var helperReplies: [(Result<Int32, Error>) -> Void] = []
    var authorizationRequests: [Bool] = []
    var authorizationReplies: [(CommandOutput) -> Void] = []
    var authorizationCancellations = 0
    var sessions: [SessionFiles] = []
    var authorizationLaunchError: WakecupError?
    var loginItem = LoginItemController(readStatus: { .notRegistered }, register: {}, unregister: {}, openSettings: {})

    init() throws {
        defaults = UserDefaults(suiteName: suite)!
        root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
    }

    deinit {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    var operations: SessionOperations {
        var operations = SessionOperations(now: { self.time }, readPower: { self.power }, readSleepDisabled: { self.disabled },
            startAssertions: { display in
                if let error = self.assertionFailure { throw error }
                self.assertionDisplays.append(display)
                self.assertionsActive = true
            }, stopAssertions: {
                self.assertionsActive = false
                self.assertionStops += 1
                self.onAssertionsStopped?()
            },
            createFiles: { config in
                let files = try SessionFiles.create(at: self.root.appendingPathComponent(config.id), configuration: config)
                self.sessions.append(files)
                return files
            }, guardianResponding: { status, now in status.hasRecentActivity(at: now) },
            authorization: { [self] _, restoreOnly in
                SessionAuthorization(run: { [weak self] completion in
                    if let error = self?.authorizationLaunchError { throw error }
                    self?.authorizationRequests.append(restoreOnly)
                    self?.authorizationReplies.append(completion)
                }, cancel: { [weak self] in self?.authorizationCancellations += 1 })
            }, usesInstalledHelper: { self.installedHelper },
            startHelper: { files, restoreOnly, completion in
                self.helperRequests.append((files.url.path, restoreOnly))
                self.helperReplies.append(completion)
            }, loginItem: loginItem,
            scheduleTicks: { _ in {} }, readLidClosed: { self.lidIsClosed },
            guardianIsRunning: { _ in self.guardianRunning })
        operations.readThermalState = { self.thermalState }
        operations.scheduleThermalChecks = { [weak self] check in
            self?.checkTemperature = check
            return {}
        }
        operations.wallNow = { self.wallStart.addingTimeInterval(self.time - 1_000) }
        return operations
    }

    func model() -> SessionModel { SessionModel(defaults: defaults, operations: operations, helper: isolatedHelper(defaults)) }

    func publish(_ phase: GuardianPhase, restored: Bool = false, phaseChangedAt: TimeInterval? = nil, deadline: TimeInterval? = 4_600) throws {
        try sessions.last!.write(SessionStatus(phase: phase, helperPID: 4242, phaseChangedAt: phaseChangedAt ?? time,
            deadline: deadline, reason: phase == .stopped ? "остановлено" : "",
            ownsSleepChange: true, sleepRestored: restored, bootID: "test-boot"), to: "status.json")
    }

    func interruptedSession() throws {
        let config = SessionConfiguration(id: UUID().uuidString, parentPID: getpid(), duration: 60,
            powerMode: .battery, threshold: 20, closedLid: true, keepDisplayOn: false)
        let files = try operations.createFiles(config)
        try publish(.active, phaseChangedAt: time - 20)
        defaults.set(files.url.path, forKey: "lastSession")
    }
}

private extension SessionModelTests {
    static func automationReportsActualOutcomes() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        let control = AutomationController(model: model, defaults: environment.defaults)
        func command(_ request: AutomationRequest) -> AutomationReply {
            control.receive(.init(request: request, viaMCP: false))
        }
        model.editClosedLid(false)
        environment.disabled = true
        let rejected = command(.init(action: .start, seconds: 90, threshold: 40, closedLid: true, display: .keepOn))
        try expect(rejected.outcome == .rejected && !model.closedLid && model.threshold == 20
                   && model.displayMode == .mayTurnOff && (try model.selectedDuration()) == 3600,
                   "A failed start must keep the previous preferences")
        environment.disabled = false
        let pending = command(.init(action: .start, seconds: 90, threshold: 40, closedLid: true, display: .keepOn))
        try expect(pending.outcome == .pending && !model.closedLid && model.threshold == 20
                   && model.displayMode == .mayTurnOff, "Authorization must not save candidate settings")
        environment.authorizationReplies[0](CommandOutput(status: 1, text: "cancelled (-128)"))
        try expect(model.phase == .idle && !model.closedLid && model.threshold == 20,
                   "Cancelled authorization must preserve the old settings")
        let closedLidStart = command(.init(action: .start, seconds: 90, threshold: 40, closedLid: true, display: .keepOn))
        try expect(closedLidStart.outcome == .pending && !model.closedLid, "Closed-lid settings must wait for activation")
        try environment.publish(.active, deadline: 1_090)
        model.tick()
        try expect(model.phase == .active && model.closedLid && model.threshold == 40 && model.displayMode == .keepOn
                   && environment.assertionDisplays == [true], "Activation must commit the pending settings exactly once")
        _ = command(.init(action: .stop))
        try environment.publish(.stopped, restored: true)
        model.tick()

        let accepted = command(.init(action: .start, seconds: 1800, threshold: 30, closedLid: false, display: .mayTurnOff))
        try expect(accepted.outcome == .completed && model.threshold == 30 && model.remaining == 1800,
                   "A successful start must persist the new settings")
        environment.assertionFailure = WakecupError(message: "Display assertion refused")
        let partial = command(.init(action: .configure, seconds: 2700, threshold: 45, display: .keepOn))
        try expect(partial.outcome.rawValue == "partiallyApplied" && model.threshold == 45
                   && model.remaining == 2700 && model.displayMode == .mayTurnOff,
                   "A display failure must report the settings already applied")

        environment.power = PowerState(onAC: false, percent: 40)
        let stoppedByThreshold = command(.init(action: .configure, threshold: 50, display: .keepOn))
        let stoppedStatus = command(.init(action: .status)).status
        try expect(stoppedByThreshold.outcome == .partiallyApplied && model.phase == .idle
                   && stoppedByThreshold.status?.settingsPartiallyApplied == true
                   && stoppedStatus?.settingsPartiallyApplied == true
                   && stoppedStatus?.threshold == 50 && stoppedStatus?.display == .mayTurnOff
                   && stoppedStatus?.message == stoppedByThreshold.message
                   && stoppedStatus?.message?.contains("battery reached the 50% threshold") == true
                   && stoppedStatus?.message?.components(separatedBy: "Wakecup stopped before the display setting could change.").count == 2,
                   "A partial application must remain visible after the new threshold stops the timer")

        let alreadyStopped = command(.init(action: .stop))
        try expect(alreadyStopped.status?.settingsPartiallyApplied == true,
                   "Stopping an already inactive timer must not erase the last settings result")

        let interrupted = try SessionTestEnvironment()
        try interrupted.interruptedSession()
        let recovery = interrupted.model()
        try interrupted.publish(.active)
        let recoveryControl = AutomationController(model: recovery, defaults: interrupted.defaults)
        let cannotStop = recoveryControl.receive(.init(request: .init(action: .stop), viaMCP: false))
        let cannotStart = recoveryControl.receive(.init(request: .init(action: .start, seconds: 90), viaMCP: false))
        try expect(cannotStop.outcome == .rejected && cannotStart.outcome == .rejected
                   && cannotStop.message?.contains("restore-sleep") == true && cannotStart.message == cannotStop.message,
                   "Stop and start must both report required sleep recovery")
        recoveryControl.mcpEnabled = true
        let token = recoveryControl.receive(.init(request: .init(action: .status), viaMCP: true)).mcpSession
        let mcpStop = recoveryControl.receive(.init(request: .init(action: .stop), viaMCP: true, mcpSession: token))
        try expect(mcpStop.message?.contains("wakecup_restore_sleep") == true && mcpStop.message?.contains("restore-sleep") == false
                   && cannotStop.message?.contains("wakecup_restore_sleep") == false, "Only show the current adapter's recovery command")
        let sent = recoveryControl.receive(.init(request: .init(action: .restoreSleep), viaMCP: false))
        try expect(sent.outcome == .pending && recovery.needsRecovery, "A guardian stop request is not confirmed recovery")
        let status = recoveryControl.receive(.init(request: .init(action: .status), viaMCP: false)).status
        try expect(status?.phase == "recovering" && status?.message == "Restoring normal sleep…" && recovery.busy,
                   "Status must report that recovery is in progress")
        let repeated = recoveryControl.receive(.init(request: .init(action: .restoreSleep), viaMCP: false))
        try expect(repeated.outcome == .pending, "A repeated recovery request must report the existing operation")
        interrupted.time += 31
        recovery.tick()
        try expect(recovery.phase == .failed && recovery.needsRecovery && !recovery.busy,
                   "Recovery waiting for the guardian must time out and allow a manual retry")
        try interrupted.publish(.stopped, restored: true)
        let restored = recoveryControl.receive(.init(request: .init(action: .restoreSleep), viaMCP: false))
        try expect(restored.outcome == .completed && !recovery.needsRecovery, "Recovery is completed when sleep is confirmed")

        let failed = try SessionTestEnvironment()
        try failed.interruptedSession()
        let failedRecovery = failed.model()
        failed.authorizationLaunchError = WakecupError(message: "Authorization launch refused")
        let failedControl = AutomationController(model: failedRecovery, defaults: failed.defaults)
        let refused = failedControl.receive(.init(request: .init(action: .restoreSleep), viaMCP: false))
        try expect(refused.outcome == .rejected && failedRecovery.needsRecovery
                   && refused.message == "Authorization launch refused", "Recovery must report an immediate authorization failure")

        print("PASS: automation preserves failed start settings and reports partial changes and recovery outcomes")
    }

    static func automationReportsDisplayChangeAfterStop() throws {
        let scenarios = [(expires: true, restorationSucceeds: false), (expires: true, restorationSucceeds: true),
                         (expires: false, restorationSucceeds: true)]
        for (expires, restorationSucceeds) in scenarios {
            let environment = try SessionTestEnvironment()
            var operations = environment.operations
            var restore: ((Result<Bool, Error>) -> Void)?
            operations.enterBacklight = { _, complete in complete(.success(()), true) }
            operations.restoreBacklight = { _, complete in restore = complete }
            let model = SessionModel(defaults: environment.defaults, operations: operations,
                                     helper: isolatedHelper(environment.defaults))
            let control = AutomationController(model: model, defaults: environment.defaults)
            func command(_ request: AutomationRequest) -> AutomationReply {
                control.receive(.init(request: request, viaMCP: false))
            }

            try model.setDisplayShortcut(.init(keyCode: 120, modifiers: DisplayShortcut.control))
            _ = command(.init(action: .configure, display: .mayTurnOff))
            let start = command(.init(action: .start, seconds: 90, closedLid: false, display: .backlightOff))
            try expect(start.outcome == .completed, "The session must start")
            environment.time += 10
            model.tick()
            try expect(model.isBacklightOff, "The backlight must turn off")

            let change = command(.init(action: .configure, seconds: 30, threshold: 45, display: .keepOn))
            try expect(change.outcome == .pending && model.threshold == 45 && restore != nil,
                       "Brightness restoration must still be pending after applying the new threshold")
            if expires {
                environment.time += 31
            } else {
                environment.power = PowerState(onAC: false, percent: 40)
            }
            model.tick()
            let stopping = command(.init(action: .status)).status
            try expect(stopping?.phase == "stopping" && stopping?.message == "Returning control to macOS…"
                       && model.busy && environment.assertionsActive,
                       "A stopped timer must report that it is returning control until brightness restoration completes")
            try expect(command(.init(action: .stop)).outcome == .pending,
                       "A repeated stop must wait for the restoration already in progress")
            if restorationSucceeds {
                restore?(.success(true))
            } else {
                restore?(.failure(WakecupError(message: "Brightness restoration refused.")))
            }
            let status = command(.init(action: .status)).status
            let displayIssue = restorationSucceeds
                ? "Wakecup stopped before the display setting could change."
                : "Brightness restoration refused."
            let expectedMessage = expires ? displayIssue : "Session ended: battery reached the 45% threshold.\n" + displayIssue
            try expect(status?.phase == (restorationSucceeds ? "idle" : "failed") && !environment.assertionsActive,
                       "Only successful restoration may report idle")
            try expect(status?.settingsPartiallyApplied == true && status?.threshold == 45
                       && status?.message == expectedMessage,
                       "After the stop, status must preserve the applied threshold, stop reason and display outcome")
            if !expires {
                try expect(model.sessionNotice?.message.text(using: { $0 }) == expectedMessage && model.settingsNotice == nil,
                           "The panel must report the stop reason and delayed display result in one notice")
            }
            if !restorationSucceeds {
                let retry = command(.init(action: .restoreBrightness))
                try expect(retry.outcome == .pending && retry.status?.phase == "stopping",
                           "Retrying failed brightness restoration must show progress again")
                restore?(.success(true))
                try expect(command(.init(action: .status)).status?.phase == "idle",
                           "A successful retry must return the reported phase to idle")
            }
        }
        print("PASS: automation reports a partial display change after a timer stops")
    }

    static func automationRejectsHelperChangesDuringSession() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        let control = AutomationController(model: model, defaults: environment.defaults)
        model.editClosedLid(false)
        model.start()
        defer { model.stop() }
        try expect(model.phase == .active, "Helper restriction requires an active session")
        control.mcpEnabled = true
        let session = control.receive(.init(request: .init(action: .status), viaMCP: true)).mcpSession
        try expect(session != nil, "MCP handshake must return a session")
        for viaMCP in [false, true] {
            let reply = control.receive(.init(request: .init(action: .helperUpdate), viaMCP: viaMCP,
                                              mcpSession: viaMCP ? session : nil))
            try expect(reply.outcome == .rejected && reply.message == "Stop the Wakecup session to update the helper."
                       && reply.status?.phase == "active" && model.helperChangeError == nil,
                       "CLI and MCP must explain a denied update without leaving a stale dialog error")
        }
    }

    static func automationIsolatesDisplayOutcomes() throws {
        let environment = try SessionTestEnvironment()
        var operations = environment.operations
        var restore: ((Result<Bool, Error>) -> Void)?
        operations.enterBacklight = { _, complete in complete(.success(()), true) }
        operations.restoreBacklight = { _, complete in restore = complete }
        let model = SessionModel(defaults: environment.defaults, operations: operations, helper: isolatedHelper(environment.defaults))
        let control = AutomationController(model: model, defaults: environment.defaults)
        func command(_ request: AutomationRequest, session: UUID? = nil) -> AutomationReply {
            control.receive(.init(request: request, viaMCP: session != nil, mcpSession: session))
        }

        try model.setDisplayShortcut(.init(keyCode: 120, modifiers: DisplayShortcut.control))
        let started = command(.init(action: .start, seconds: 90, closedLid: false, display: .backlightOff))
        try expect(started.outcome == .completed, "Countdown scheduling completes the start")
        environment.time += 10
        model.tick()
        try expect(model.isBacklightOff, "Test setup must turn off the backlight")

        let configured = command(.init(action: .configure, seconds: 120, threshold: 45, display: .keepOn))
        try expect(configured.outcome == .pending && model.remaining == 120 && model.threshold == 45,
                   "The timer and power must be applied before asynchronous display restoration")
        model.discardSettingsDraft()
        control.mcpEnabled = true
        let session = control.receive(.init(request: .init(action: .status), viaMCP: true)).mcpSession
        try expect(session != nil, "MCP handshake must return a session")
        let helperMode = command(.init(action: .helperUse, useHelper: false), session: session)
        try expect(helperMode.outcome == .completed && helperMode.status?.displayTransitioning == true,
                   "An unrelated MCP command must complete while display restoration is pending")

        restore?(.failure(WakecupError(message: "Brightness restoration refused.")))
        model.discardSettingsDraft()
        let status = command(.init(action: .status))
        try expect(status.status?.settingsPartiallyApplied == true
                   && status.status?.message == "Brightness restoration refused. Retry only the settings that did not change.",
                   "Status must report the partial change even after the panel closes")
        let cancel = command(.init(action: .cancelBlackout), session: session)
        try expect(cancel.outcome == .completed && cancel.message == nil,
                   "Cancelling an absent countdown must not report an earlier display error")
        let retry = command(.init(action: .configure, display: .keepOn))
        try expect(retry.outcome == .pending, "The display change alone can be retried")
        restore?(.success(true))
        let recovered = command(.init(action: .status))
        try expect(recovered.status?.settingsPartiallyApplied == false && recovered.status?.message == nil
                   && model.displayMode == .keepOn && model.remaining == 120,
                   "Retrying the display change must leave the updated timer intact")
        model.stop()
        print("PASS: CLI and MCP report the requested operation while display work is pending or failed")
    }

    static func automationUsesAppliedSettings() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        let control = AutomationController(model: model, defaults: environment.defaults)
        func cli(_ request: AutomationRequest) -> AutomationReply {
            control.receive(.init(request: request, viaMCP: false))
        }
        func mcp(_ request: AutomationRequest, session: UUID? = nil) -> AutomationReply {
            control.receive(.init(request: request, viaMCP: true, mcpSession: session))
        }
        model.selectEndDate(model.currentDate.addingTimeInterval(9))
        try expect(!model.durationInputIsValid, "The panel must reject an end time less than 10 seconds away")
        model.selectEndDate(model.currentDate.addingTimeInterval(10))
        try expect(model.durationInputIsValid, "The panel must accept an end time 10 seconds away")
        let tooShort = cli(.init(action: .start, seconds: 9, closedLid: false))
        try expect(tooShort.outcome == .rejected && model.phase == .idle, "CLI must reject durations below 10 seconds")
        let minimum = cli(.init(action: .start, seconds: 10, closedLid: false))
        try expect(minimum.outcome == .completed && model.remaining == 10, "CLI must accept a 10-second duration")
        _ = cli(.init(action: .stop))
        let started = cli(.init(action: .start, seconds: 3600, closedLid: false))
        try expect(started.outcome == .completed && model.phase == .active, "CLI must start the model's timer")
        model.editThreshold(40)
        model.setEndTimeInputInvalid(true)
        let extendedWithDraft = cli(.init(action: .adjust, seconds: 1800))
        try expect(extendedWithDraft.outcome == .completed && model.remaining == 5400
                   && model.endTimeInputInvalid && model.selectedThreshold == 40 && model.threshold == 20,
                   "A remote adjustment must ignore and preserve uncommitted panel input")
        let configuredWithDraft = cli(.init(action: .configure, allowBattery: false))
        try expect(configuredWithDraft.outcome == .completed && !model.selectedAllowBattery
                   && model.selectedThreshold == 40 && model.threshold == 20,
                   "A panel threshold draft must not override an externally applied power mode")
        try expect(mcp(.init(action: .status)).mcpSession == nil, "MCP must not start when disabled")
        control.mcpEnabled = true
        let session = mcp(.init(action: .status)).mcpSession
        try expect(session != nil, "Enabling MCP must permit a connection")
        let restarted = AutomationController(model: model, defaults: environment.defaults)
        let probe = AutomationEnvelope(request: .init(action: .status), viaMCP: true)
        try expect(restarted.receive(probe).mcpSession == session,
                   "Restarting Wakecup with MCP enabled must preserve the current connection")
        let activeStatus = restarted.receive(.init(request: .init(action: .status), viaMCP: true, mcpSession: session))
        try expect(activeStatus.outcome == .completed && activeStatus.status?.remainingSeconds == 5400,
                   "The reconnected client must read the active timer without changing it")
        let shortenedWithDraft = mcp(.init(action: .adjust, seconds: -1800), session: session)
        try expect(shortenedWithDraft.outcome == .completed && model.remaining == 3600
                   && model.endTimeInputInvalid && model.selectedThreshold == 40,
                   "MCP must operate on the same applied timer while preserving the panel draft")
        model.discardSettingsDraft()
        let shortSetting = mcp(.init(action: .configure, seconds: 9), session: session)
        try expect(shortSetting.outcome == .rejected && model.remaining == 3600,
                   "MCP must reject a duration below 10 seconds without changing the active timer")
        for seconds in [-9, 0, 9] {
            let reply = mcp(.init(action: .adjust, seconds: seconds), session: session)
            try expect(reply.outcome == .rejected && model.remaining == 3600,
                       "An adjustment smaller than 10 seconds must leave the timer unchanged")
        }
        let extended = mcp(.init(action: .adjust, seconds: 10), session: session)
        try expect(extended.outcome == .completed && model.remaining == 3610, "Accept a 10-second extension")
        let shortened = cli(.init(action: .adjust, seconds: -10))
        try expect(shortened.outcome == .completed && model.remaining == 3600, "Accept a 10-second reduction")
        let adjusted = mcp(.init(action: .adjust, seconds: 1800), session: session)
        try expect(adjusted.outcome == .completed && model.remaining == 5400, "MCP must extend the same timer")
        let invalid = mcp(.init(action: .configure, threshold: 99, closedLid: true), session: session)
        try expect(invalid.outcome == .rejected && !model.closedLid && model.threshold == 20,
                   "Invalid settings must be rejected before applying other options")
        control.mcpEnabled = false
        try expect(mcp(.init(action: .stop), session: session).outcome == .rejected && model.phase == .active,
                   "Disabling MCP must keep the active timer and reject existing clients")
        try expect(cli(.init(action: .status)).outcome == .completed, "CLI must work when MCP is disabled")
        let restartedDisabled = AutomationController(model: model, defaults: environment.defaults)
        try expect(restartedDisabled.receive(probe).mcpSession == nil, "Restarting must preserve explicit MCP revocation")
        control.mcpEnabled = true
        let newSession = mcp(.init(action: .status)).mcpSession
        try expect(newSession != nil && newSession != session, "Re-enabling MCP must require a new connection")
        let restartedReenabled = AutomationController(model: model, defaults: environment.defaults)
        try expect(restartedReenabled.receive(probe).mcpSession == newSession &&
                   restartedReenabled.receive(.init(request: .init(action: .stop), viaMCP: true, mcpSession: session)).outcome == .rejected,
                   "An explicitly revoked client must remain revoked after restarting Wakecup")
        try expect(mcp(.init(action: .stop), session: session).outcome == .rejected, "An old connection must remain revoked")
        let stopped = mcp(.init(action: .stop), session: newSession)
        try expect(stopped.outcome == .completed && model.phase == .idle, "MCP must stop the existing timer")
        let updated = AutomationController(model: model, defaults: environment.defaults, build: "1.2.0:12")
        let updatedSession = updated.receive(probe).mcpSession
        try expect(updated.mcpEnabled && updatedSession != nil && updatedSession != newSession,
                   "A changed Wakecup build must preserve MCP opt-in and replace its grant")
        let stale = updated.receive(.init(request: .init(action: .start, seconds: 3600, closedLid: false),
                                          viaMCP: true, mcpSession: newSession))
        try expect(stale.outcome == .rejected && model.phase == .idle, "A bridge from the previous build must not run commands")
        let updatedRestart = AutomationController(model: model, defaults: environment.defaults, build: "1.2.0:12")
        try expect(updatedRestart.receive(probe).mcpSession == updatedSession,
                   "Restarting the updated build must retain its new grant")
        let legacy = try SessionTestEnvironment()
        legacy.defaults.set(true, forKey: "mcpEnabled")
        let legacySession = UUID()
        legacy.defaults.set(legacySession.uuidString, forKey: "mcpSession")
        let migrated = AutomationController(model: model, defaults: legacy.defaults)
        let migratedSession = migrated.receive(probe).mcpSession
        let migratedRestart = AutomationController(model: model, defaults: legacy.defaults)
        try expect(legacy.defaults.bool(forKey: "mcpEnabled") && migratedSession != nil && migratedSession != legacySession
                   && migratedRestart.receive(probe).mcpSession == migratedSession,
                   "A build without a stored build identifier must replace the old grant and preserve MCP opt-in")
        print("PASS: CLI and MCP share the running model and keep UI drafts isolated")
    }

    static func lifecycleTests() throws {
        try livePowerPolicyChanges()
        try liveDisplayChanges()
        try predictablePowerBlocks()
        try openLidStartExtendAndStop()
        try openLidTimeAndPowerLimits()
        try closedLidAuthorizationAndStop()
        try passwordCancellation()
        try authorizationLaunchFailure()
        try ambiguousAuthorizationFailure()
        try delayedArmingAfterAuthorization()
        try unreadableStartupStillTracksRecovery()
        try failedStopWriteCanBeRetried()
        try reopenWithMissingStatusCanBeRetried()
        try reopenWhileGuardianIsPreparing()
        try stopDuringAuthorizationAndIgnoreOldReply()
        try guardianStartupTimeout()
        try lostHelperReplySendsStop()
        try recoveryCompletionAndTimeout()
        try helperRecoveryFailureIsImmediate()
        try lateRecoveryReplyCannotFailNewAttempt()
        try passwordRecoveryAndFailedRestoration()
        try missingStatusTimeout()
        try startupSafetyFailures()
        try unknownGuardianPhaseRequiresRecovery()
        try liveSettingsTests()
    }

    static func predictablePowerBlocks() throws {
        for closedLid in [true, false] {
            let environment = try SessionTestEnvironment()
            environment.power = PowerState(onAC: false, percent: 62)
            let model = environment.model()
            model.editClosedLid(closedLid)
            model.editAllowBattery(false)
            try expect(model.startPowerRestriction == .chargerRequired, "No charger must update button availability")
            model.start()
            try expect(model.phase == .idle && model.message == nil && environment.sessions.isEmpty,
                "No charger must block Start without adding an error card")
            try expect(environment.authorizationRequests.isEmpty && environment.helperRequests.isEmpty && !environment.assertionsActive,
                "Blocked Start must have no system side effects")
            model.editAllowBattery(true)
            try expect(model.startPowerRestriction == nil, "Allowing battery operation must immediately unblock Start")
            model.editThreshold(50)
            for charge in [49, 50] {
                environment.power = PowerState(onAC: false, percent: charge)
                model.tick()
                try expect(model.startPowerRestriction == .lowCharge(50), "Selected threshold must control button availability")
                model.start()
                try expect(model.phase == .idle && model.message == nil && environment.sessions.isEmpty,
                    "Charge at or below threshold must block Start without an error card")
            }
            model.editThreshold(20)
            try expect(model.startPowerRestriction == nil, "Lowering threshold must immediately unblock Start")
            model.editThreshold(50)
            environment.power = PowerState(onAC: true, percent: 10)
            model.start()
            try expect(model.phase == (closedLid ? .authorizing : .active) && environment.sessions.count == (closedLid ? 1 : 0),
                "Connecting power must permit Start even below the threshold")
            model.power = PowerState(onAC: false, percent: 1)
            try expect(model.startPowerRestriction == nil, "Power restrictions must not block Stop during startup or activity")
            model.stop()
        }
        print("PASS: charger and charge limits block Start without error cards; connecting power permits Start")
    }

    static func livePowerPolicyChanges() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.editClosedLid(false)
        model.start()
        let deadline = model.deadline
        model.editAllowBattery(false)
        model.applySettingsDraft()
        try expect(model.phase == .active && model.deadline == deadline, "Changing power policy on AC must preserve the timer")
        environment.power = .init(onAC: false, percent: 80)
        model.tick()
        try expect(model.phase == .idle && !environment.assertionsActive, "Live AC-only policy must stop on unplug, rather than keep the old battery permission")
        print("PASS: live battery permission changes the running policy without resetting its timer")
    }

    static func liveDisplayChanges() throws {
        for closedLid in [false, true] {
            let environment = try SessionTestEnvironment()
            let model = environment.model()
            model.editClosedLid(closedLid)
            model.selectEndTimePreset(180)
            model.start()
            if closedLid { try environment.publish(.active); model.tick() }
            try expect(model.phase == .active, "Display-change fixture must be active")
            let deadline = model.deadline
            let session = environment.sessions.last
            let configuration = try session?.read("configuration.json", as: SessionConfiguration.self)
            let authorizations = environment.authorizationRequests.count
            let helperRequests = environment.helperRequests.count
            let controlBefore = try session.map { try Data(contentsOf: $0.url.appendingPathComponent("control.json")) }
            model.selectDisplayMode(.keepOn)
            model.applySettingsDraft()
            try expect(environment.assertionDisplays == [false, true], "Enabling display during a timer must update live assertions")
            try expect(environment.defaults.string(forKey: "displayMode") == DisplayMode.keepOn.rawValue, "Successful display changes must persist")
            model.selectDisplayMode(.mayTurnOff)
            model.applySettingsDraft()
            try expect(environment.assertionDisplays == [false, true, false], "Disabling display during a timer must update live assertions")
            try expect(environment.defaults.string(forKey: "displayMode") == DisplayMode.mayTurnOff.rawValue, "Disabling display must persist")
            model.selectDisplayMode(.mayTurnOff)
            model.applySettingsDraft()
            try expect(environment.assertionDisplays == [false, true, false], "Unchanged display values must not churn assertions")
            environment.assertionFailure = WakecupError(message: "controlled display failure")
            model.selectDisplayMode(.keepOn)
            model.applySettingsDraft()
            try expect(!model.keepDisplayOn && environment.defaults.string(forKey: "displayMode") == DisplayMode.mayTurnOff.rawValue, "Failed live changes must preserve the old setting and preference")
            try expect(model.displayControlError != nil, "Display failure must be explained without failing the running mode")
            try expect(model.phase == .active && model.deadline == deadline && environment.assertionsActive, "Display changes and failures must preserve the active timer and system sleep prevention")
            try expect(environment.sessions.count == (closedLid ? 1 : 0) && environment.sessions.last === session,
                       "Display changes must preserve the existing session")
            let unchanged = try session?.read("configuration.json", as: SessionConfiguration.self)
            try expect(unchanged == configuration, "Display changes must not rewrite the guardian's trusted configuration")
            let controlAfter = try session.map { try Data(contentsOf: $0.url.appendingPathComponent("control.json")) }
            try expect(controlAfter == controlBefore, "Changing display must not change guardian controls")
            try expect(environment.authorizationRequests.count == authorizations && environment.helperRequests.count == helperRequests, "Display changes must not request privilege or restart a helper")
            environment.assertionFailure = nil
            model.selectDisplayMode(.keepOn)
            model.applySettingsDraft()
            try expect(model.keepDisplayOn && model.displayControlError == nil, "Retrying a display change must succeed and clear the error")
            model.stop()
        }
        print("PASS: live display changes preserve timer/guardian, persist success, roll back failures and require no authorization")
    }

    static func openLidStartExtendAndStop() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.editClosedLid(false)
        model.selectDisplayMode(.keepOn)
        model.start()
        try expect(model.phase == .active && model.deadline == 4_600, "Open-lid start must activate the selected timer")
        try expect(environment.assertionsActive && environment.assertionDisplays == [true], "Open-lid start must hold the requested display assertion")
        try expect(environment.authorizationRequests.isEmpty && environment.helperRequests.isEmpty, "Open-lid start must need no privileged request")
        try expect(environment.sessions.isEmpty && environment.defaults.string(forKey: "lastSession") == nil,
                   "Open-lid Start must not create guardian files or set a recovery pointer")
        model.selectEndDate(model.endDate!.addingTimeInterval(120)); model.applySettingsDraft()
        try expect(model.deadline == 4_720 && model.remaining == 3_720, "Extension must update the active timer")
        model.stop()
        try expect(model.phase == .idle && model.deadline == nil && !environment.assertionsActive, "Stop must clear the timer and release assertions")
        try expect(model.message == nil, "Manual stop must not leave a redundant status notice")
        try expect(environment.sessions.isEmpty, "Changing or stopping an open-lid timer must not create guardian files")
        print("PASS: open-lid start, assertions, extension and clean stop")
    }

    static func openLidTimeAndPowerLimits() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.editClosedLid(false)
        model.selectEndDate(model.currentDate.addingTimeInterval(60))
        model.start()
        environment.time += 59
        model.tick()
        try expect(model.phase == .active && model.remaining == 1, "Session must remain active before its deadline")
        environment.time += 1
        model.tick()
        try expect(model.phase == .idle && !environment.assertionsActive, "Deadline must end the session and release assertions")
        try expect(model.message == nil, "A timer ending on schedule must not leave a notice")
        model.editAllowBattery(false)
        model.start()
        environment.power = PowerState(onAC: false, percent: 80)
        model.tick()
        try expect(model.phase == .idle && model.message?.arguments == ["зарядка отключена"] && !environment.assertionsActive,
                   "Disconnecting AC in AC-only mode must stop the session")
        model.editAllowBattery(true)
        environment.power = PowerState(onAC: false, percent: 80)
        model.start()
        environment.power = PowerState(onAC: false, percent: Int(model.threshold))
        model.tick()
        try expect(model.phase == .idle && !environment.assertionsActive && model.message?.arguments == ["заряд достиг порога 20%"],
                   "Battery threshold must retain its stop reason")
        print("PASS: controllable clock and power stop the session at their boundaries")
    }

    static func closedLidAuthorizationAndStop() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        var presentationRequests = 0
        model.showRequested = { presentationRequests += 1 }
        model.start()
        try expect(model.phase == .authorizing && model.waitingForPassword, "Password mode must wait for authorization")
        try expect(environment.authorizationRequests == [false] && !environment.assertionsActive, "Assertions must wait until the guardian confirms activation")
        environment.authorizationReplies[0](CommandOutput(status: 0, text: ""))
        try expect(model.phase == .authorizing, "Successful authorization alone must not claim an active session")
        try environment.publish(.active)
        model.tick()
        model.tick()
        try expect(model.phase == .active && model.deadline == 4_600 && environment.assertionDisplays == [false], "Fresh guardian status must activate assertions exactly once")
        try expect(presentationRequests == 0, "Successful closed-lid activation must not request another window")
        model.stop()
        let control = try environment.sessions.last!.read("control.json", as: SessionControl.self)
        try expect(model.phase == .stopping && control.stop && environment.assertionsActive, "Closed-lid stop must request restoration before finishing")
        try environment.publish(.restoring)
        model.tick()
        let sessionPath = environment.sessions.last!.url.path
        try expect(model.phase == .stopping && FileManager.default.fileExists(atPath: sessionPath),
                   "Keep recovery files while sleep restoration is in progress")
        try environment.publish(.stopped, restored: true)
        model.tick()
        try expect(model.phase == .idle && !model.needsRecovery && !environment.assertionsActive, "Confirmed restoration must complete the stop")
        try expect(model.message == nil, "Confirmed manual closed-lid stop must not leave a redundant notice")
        try expect(!FileManager.default.fileExists(atPath: sessionPath) && environment.defaults.string(forKey: "lastSession") == nil,
                   "Confirmed restoration removes session files and clears the recovery pointer")
        print("PASS: password authorization, guardian activation and confirmed closed-lid stop")
    }

    static func passwordCancellation() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.start()
        let path = environment.sessions.last!.url.path
        environment.authorizationReplies[0](CommandOutput(status: 1, text: "User canceled. (-128)"))
        try expect(!FileManager.default.fileExists(atPath: path) && environment.defaults.string(forKey: "lastSession") == nil,
                   "Confirmed password cancellation must remove the unstarted session and its recovery pointer")
        try expect(model.phase == .idle && !model.needsRecovery && model.deadline == nil && !environment.assertionsActive,
                   "Confirmed cancellation must finish without enabling assertions or waiting for the guardian")
        try expect(model.message?.key == "Request cancelled. The session was not started.", "Cancellation must preserve its specific explanation")
        try expect(environment.authorizationRequests.count == 1 && environment.helperRequests.isEmpty, "Cancellation must not launch another privileged request")
        print("PASS: password cancellation produces a clean stop without privileged retry")
    }

    static func authorizationLaunchFailure() throws {
        let environment = try SessionTestEnvironment()
        environment.authorizationLaunchError = WakecupError(message: "Could not launch authorization")
        let model = environment.model()
        model.start()
        let path = environment.sessions.last!.url.path
        try expect(model.phase == .failed && !model.needsRecovery && environment.defaults.string(forKey: "lastSession") == nil
                   && !FileManager.default.fileExists(atPath: path),
                   "A failure before the authorization process launches must remove the unstarted session")
    }

    static func ambiguousAuthorizationFailure() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.start()
        let files = environment.sessions.last!
        let guardian = try SessionFiles(url: files.url)
        try expect(try guardian.tryLockGuardianAccess(), "The fake guardian must be able to take the session lock")
        defer { guardian.unlockGuardianAccess() }
        environment.authorizationReplies[0](CommandOutput(status: 1, text: "Command -128 timed out. (-1712)"))
        let control = try files.read("control.json", as: SessionControl.self)
        try expect(model.phase == .stopping && control.stop && FileManager.default.fileExists(atPath: files.url.path),
                   "An uncertain authorization failure must keep the files and record Stop for a possibly launched guardian")
        environment.time += 6
        model.tick()
        try expect(model.phase == .stopping, "An unconfirmed stop must continue monitoring a guardian that holds the session lock")
        model.start()
        try expect(environment.sessions.count == 1, "A new session must not replace the unconfirmed one")
        try environment.publish(.arming)
        model.tick()
        try expect(model.phase == .stopping && !environment.assertionsActive,
                   "Late arming must not restart a stopped session")
        try environment.publish(.failed)
        model.tick()
        try expect(model.phase == .failed && model.needsRecovery
                   && environment.defaults.string(forKey: "lastSession") == files.url.path,
                   "Failed restoration after late arming must preserve the recovery path")
    }

    static func delayedArmingAfterAuthorization() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.start()
        environment.authorizationReplies[0](CommandOutput(status: 0, text: ""))
        environment.time += 6
        try environment.publish(.arming)
        model.tick()
        let control = try environment.sessions.last!.read("control.json", as: SessionControl.self)
        try expect(model.phase == .authorizing && !control.stop && !environment.assertionsActive,
                   "Fresh arming must not hit the timeout for a guardian that has yet to start")
        try environment.publish(.active)
        model.tick()
        try expect(model.phase == .active && environment.assertionsActive,
                   "A delayed guardian must start normally after confirming activation")
        model.stop()
    }

    static func reopenWhileGuardianIsPreparing() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.start()
        let files = environment.sessions.last!
        let guardian = try SessionFiles(url: files.url)
        try expect(try guardian.tryLockGuardianAccess(), "The fake guardian must be able to take the session lock")
        defer { guardian.unlockGuardianAccess() }
        let reopened = environment.model()
        let control = try files.read("control.json", as: SessionControl.self)
        try expect(reopened.phase == .stopping && control.stop, "Relaunch must fence a guardian that was still preparing")
        environment.time += 6
        reopened.tick()
        try expect(reopened.phase == .stopping, "Relaunch must keep watching until the guardian exits")
        environment.time += SessionStatus.responseTimeout
        reopened.tick()
        try expect(reopened.phase == .failed && reopened.needsRecovery
                   && reopened.message?.key == "Could not confirm that the guardian stopped.",
                   "An extended wait on the lock must offer recovery rather than spin indefinitely")
        try environment.publish(.failed)
        reopened.tick()
        try expect(reopened.needsRecovery && reopened.phase == .failed, "Relaunch must surface a delayed restoration failure")
    }

    static func unreadableStartupStillTracksRecovery() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.start()
        let files = environment.sessions.last!
        environment.authorizationReplies[0](CommandOutput(status: 1, text: "Authorization timed out. (-1712)"))
        try FileManager.default.removeItem(at: files.url.appendingPathComponent("status.json"))
        model.tick()
        environment.time += 10
        model.tick()
        try expect(model.phase == .failed && model.needsRecovery, "A missing startup status must leave recovery available")
        model.start()
        try expect(environment.sessions.count == 1, "Unconfirmed recovery must not lose the original session")
        try files.write(SessionStatus(phase: .failed, reason: "Late restoration failed",
            ownsSleepChange: true, sleepRestored: false), to: "status.json")
        model.tick()
        try expect(model.message?.arguments == ["Late restoration failed"] && model.needsRecovery,
                   "Late restoration failure must replace the read error")
        try environment.publish(.stopped, restored: true)
        model.tick()
        try expect(model.phase == .idle && !model.needsRecovery, "Late successful restoration must re-enable Start")
    }

    static func failedStopWriteCanBeRetried() throws {
        for guardianStarted in [false, true] {
            let environment = try SessionTestEnvironment()
            let model = environment.model()
            model.start()
            let files = environment.sessions.last!
            let path = files.url.appendingPathComponent("control.json")
            try FileManager.default.removeItem(at: path)
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
            environment.authorizationReplies[0](CommandOutput(status: 0, text: ""))
            environment.time += 6
            model.tick()
            try expect(model.phase == .failed && model.needsRecovery && model.message?.key == "Could not send the stop request to the guardian.",
                       "A Stop write failure must expose a retry without waiting on the status-read timer")
            model.recover()
            try expect(model.needsRecovery && environment.authorizationRequests == [false],
                       "A repeated I/O failure must not launch another authorization")
            try FileManager.default.removeItem(at: path)
            if guardianStarted {
                try environment.publish(.active)
                model.recover()
                let control = try files.read("control.json", as: SessionControl.self)
                try expect(control.stop && environment.authorizationRequests == [false] && model.needsRecovery,
                           "Retry must send Stop to the live guardian without a new authorization")
                try environment.publish(.stopped, restored: true)
                model.tick()
            } else {
                model.recover()
            }
            try expect(model.phase == .idle && !model.needsRecovery && !FileManager.default.fileExists(atPath: files.url.path),
                       "Retry after the write obstruction is removed must allow another session")
        }
    }

    static func reopenWithMissingStatusCanBeRetried() throws {
        let environment = try SessionTestEnvironment()
        environment.model().start()
        let files = environment.sessions.last!
        try FileManager.default.removeItem(at: files.url.appendingPathComponent("status.json"))
        let reopened = environment.model()
        try expect(reopened.phase == .failed && reopened.needsRecovery, "Restart must retain a session with missing status")
        environment.disabled = true
        reopened.recover()
        try expect(reopened.needsRecovery, "Missing status cannot be dismissed while system sleep is disabled")
        environment.disabled = false
        reopened.recover()
        try expect(reopened.phase == .idle && !reopened.needsRecovery && environment.defaults.string(forKey: "lastSession") == nil,
                   "With no writer and sleep enabled, retry must release the recovery block even without status")
    }

    static func guardianStartupTimeout() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.start()
        environment.authorizationReplies[0](CommandOutput(status: 0, text: ""))
        environment.time += 6
        model.tick()
        let path = environment.sessions.last!.url.path
        try expect(model.phase == .failed && !model.needsRecovery
                   && !FileManager.default.fileExists(atPath: path),
                   "An unstarted guardian after authorization must time out and clean up the fenced session")
        try expect(model.message?.key == "The guardian did not start. Sleep settings were not confirmed.", "Startup timeout must explain the unconfirmed state")
        print("PASS: successful authorization without guardian activation times out safely")
    }

    static func lostHelperReplySendsStop() throws {
        let environment = try SessionTestEnvironment()
        environment.installedHelper = true
        let model = environment.model()
        model.start()
        try expect(model.phase == .authorizing && !model.waitingForPassword && environment.helperRequests.count == 1, "Installed mode must issue one helper request")
        try environment.publish(.active)
        environment.helperReplies[0](.failure(WakecupError(message: "reply lost")))
        let control = try environment.sessions.last!.read("control.json", as: SessionControl.self)
        try expect(model.phase == .stopping && control.stop, "Lost helper reply must send stop even when the guardian started")
        model.tick()
        try expect(environment.helperRequests.count == 1 && environment.authorizationRequests.isEmpty, "Lost reply must never replay the helper request or fall back to a password")
        try expect(!environment.assertionsActive, "A stopped startup must not activate local assertions")
        try environment.publish(.stopped, restored: true)
        model.tick()
        try expect(model.phase == .idle && !model.needsRecovery && model.message?.key == "Helper request failed: %@", "Confirmed restoration after lost reply must retain the request failure explanation")
        print("PASS: lost helper reply sends durable stop and never replays start")
    }

    static func recoveryCompletionAndTimeout() throws {
        let environment = try SessionTestEnvironment()
        environment.installedHelper = true
        try environment.interruptedSession()
        let model = environment.model()
        try expect(model.phase == .failed && model.needsRecovery, "Interrupted owned sleep change must block new sessions")
        model.start()
        try expect(environment.sessions.count == 1 && environment.helperRequests.isEmpty, "Recovery requirement must reject a new start")
        model.recover()
        try expect(model.phase == .authorizing && environment.helperRequests.count == 1 && environment.helperRequests[0].restoreOnly, "Recovery must request restore-only for the existing session")
        environment.helperReplies[0](.success(4242))
        try environment.publish(.stopped, restored: true)
        model.tick()
        try expect(model.phase == .idle && !model.needsRecovery, "Restored terminal status must finish recovery")

        let timeout = try SessionTestEnvironment()
        timeout.installedHelper = true
        try timeout.interruptedSession()
        let waiting = timeout.model()
        waiting.recover()
        timeout.time += 29
        waiting.tick()
        try expect(waiting.phase == .authorizing && waiting.needsRecovery, "Recovery must remain pending before the 30-second limit")
        timeout.time += 2
        waiting.tick()
        try expect(waiting.phase == .failed && waiting.needsRecovery, "Recovery timeout must retain the recovery requirement")
        try timeout.publish(.stopped, restored: true)
        waiting.tick()
        try expect(waiting.phase == .idle && !waiting.needsRecovery && timeout.helperRequests.count == 1, "Late restoration must clear recovery without another root request")
        let failed = try SessionTestEnvironment()
        failed.installedHelper = true
        try failed.interruptedSession()
        let recovering = failed.model()
        recovering.recover()
        failed.helperReplies[0](.failure(WakecupError(message: "Confirming sleep restoration timed out")))
        try expect(recovering.needsRecovery && recovering.message?.key == "Helper request failed: %@",
                   "Show the helper failure while normal sleep is unconfirmed")
        try failed.publish(.stopped, restored: true)
        recovering.tick()
        try expect(recovering.phase == .idle && !recovering.needsRecovery && recovering.message == nil,
                   "Confirmed sleep restoration must clear the old recovery error")
        print("PASS: restore-only recovery, recovery timeout and late restoration")
    }

    static func lateRecoveryReplyCannotFailNewAttempt() throws {
        let environment = try SessionTestEnvironment()
        environment.installedHelper = true
        try environment.interruptedSession()
        let model = environment.model()
        model.recover()
        let oldReply = environment.helperReplies[0]
        environment.time += 31
        model.tick()
        try expect(model.phase == .failed && model.needsRecovery, "Recovery must time out after 30 seconds")
        model.recover()
        try expect(model.phase == .authorizing && environment.helperReplies.count == 2, "A timed-out recovery may be retried")
        oldReply(.failure(WakecupError(message: "old request timed out")))
        try expect(model.phase == .authorizing && model.needsRecovery, "An old reply must not fail a new recovery attempt")
        try environment.publish(.stopped, restored: true)
        model.tick()
        try expect(model.phase == .idle && !model.needsRecovery, "Late confirmed restoration must still be accepted")
        print("PASS: late helper replies cannot change a new recovery attempt")
    }

    static func helperRecoveryFailureIsImmediate() throws {
        let environment = try SessionTestEnvironment()
        environment.installedHelper = true
        try environment.interruptedSession()
        let model = environment.model()
        let files = environment.sessions.last!
        let before = try Data(contentsOf: files.url.appendingPathComponent("status.json"))
        model.recover()
        try expect(model.phase == .authorizing && environment.helperReplies.count == 1, "Recovery must issue one helper request")
        environment.helperReplies[0](.failure(WakecupError(message: "Automatic recovery could not establish exclusive ownership. Try recovery again; if it still fails, use the manual recovery guide.")))
        try expect(environment.time == 1_000 && model.phase == .failed && model.needsRecovery,
            "Recovery refusal must leave busy state immediately without waiting for the 30-second timeout")
        try expect(model.message?.key == "Helper request failed: %@" && environment.helperRequests.count == 1
            && environment.authorizationRequests.isEmpty, "Refusal must show its reason without replay or password fallback")
        let after = try Data(contentsOf: files.url.appendingPathComponent("status.json"))
        try expect(after == before,
            "Reporting a failed recovery must preserve the original ownership/restoration status")
        print("PASS: helper recovery refusal is immediate, preserves ownership and never retries privileged work")
    }

    static func startupSafetyFailures() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        environment.disabled = true
        model.start()
        try expect(model.phase == .failed && environment.sessions.isEmpty && environment.authorizationRequests.isEmpty, "An existing disabled-sleep setting must prevent privileged startup")
        environment.disabled = false
        environment.power = nil
        model.start()
        try expect(model.phase == .failed && environment.sessions.isEmpty, "Unknown power must reject startup before creating session files")
        environment.power = PowerState(onAC: true, percent: 80)
        environment.assertionFailure = WakecupError(message: "assertions refused")
        model.editClosedLid(false)
        model.start()
        try expect(model.phase == .failed && !environment.assertionsActive && model.deadline == nil, "Assertion failure must leave a failed session without an active timer")
        print("PASS: preflight and assertion failures do not start an unsafe session")
    }
    static func unknownGuardianPhaseRequiresRecovery() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.start()
        try environment.publish(.active)
        model.tick()
        try expect(model.phase == .active, "The fixture must be running before the guardian status changes")
        let files = environment.sessions.last!
        let path = files.url.appendingPathComponent("status.json")
        let originalStatus = try Data(contentsOf: path)
        guard var wireStatus = try JSONSerialization.jsonObject(with: originalStatus) as? [String: Any] else {
            throw WakecupError(message: "The fixture status must be a JSON object")
        }
        wireStatus["phase"] = "future-guardian-phase"
        try JSONSerialization.data(withJSONObject: wireStatus).write(to: path)
        model.tick()
        try expect(model.phase == .failed && model.needsRecovery && !model.busy,
                   "An unknown guardian phase must result in explicit recovery instead of a busy session")
        let control = try files.read("control.json", as: SessionControl.self)
        try expect(control.stop, "Unknown guardian state must still request a safe stop")
        let relaunched = environment.model()
        try expect(relaunched.needsRecovery && relaunched.phase == .failed,
                   "Reopening Wakecup must retain the recovery requirement for an unknown phase")
        try environment.publish(.stopped, restored: true)
        relaunched.tick()
        try expect(!relaunched.needsRecovery && relaunched.phase == .idle,
                   "A confirmed restoration must still clear the recovery requirement")
        print("PASS: unknown guardian phase requires recovery and accepts later confirmed restoration")
    }

    static func stopDuringAuthorizationAndIgnoreOldReply() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.start()
        let previousFiles = environment.sessions.last!
        model.stop()
        let control = try previousFiles.read("control.json", as: SessionControl.self)
        try expect(model.phase == .stopping && control.stop && environment.authorizationCancellations == 1,
            "Stop while awaiting a password must cancel authorization and persist stop")
        try previousFiles.write(SessionStatus(phase: .stopped), to: "status.json")
        model.tick()
        model.start()
        try expect(model.phase == .authorizing && environment.authorizationRequests.count == 2, "A clean stop must permit a new request")
        environment.authorizationReplies[0](CommandOutput(status: 1, text: "-128"))
        let currentControl = try environment.sessions.last!.read("control.json", as: SessionControl.self)
        try expect(model.phase == .authorizing && !currentControl.stop && model.message == nil,
            "An old authorization reply must not cancel the new session")
        print("PASS: stop cancels pending authorization and old replies cannot change a new session")
    }

    static func passwordRecoveryAndFailedRestoration() throws {
        let environment = try SessionTestEnvironment()
        try environment.interruptedSession()
        let model = environment.model()
        model.recover()
        try expect(model.waitingForPassword && environment.authorizationRequests == [true], "Password recovery must request restore-only authorization")
        try environment.publish(.stopped, restored: true)
        environment.authorizationReplies[0](CommandOutput(status: 0, text: ""))
        try expect(model.phase == .idle && !model.needsRecovery, "Password recovery must finish only after restored status")

        let failed = try SessionTestEnvironment()
        try failed.interruptedSession()
        let failure = failed.model()
        failure.recover()
        failed.authorizationReplies[0](CommandOutput(status: 1, text: "-128"))
        try expect(failure.phase == .failed && failure.needsRecovery, "Cancelled recovery must preserve the recovery requirement")
        try failed.publish(.failed)
        failure.tick()
        try expect(failure.needsRecovery, "A failed status without restoration must not clear recovery")
        print("PASS: password recovery accepts confirmed restoration and preserves failed recovery")
    }

    static func missingStatusTimeout() throws {
        let environment = try SessionTestEnvironment()
        environment.installedHelper = true
        let model = environment.model()
        model.start()
        try environment.publish(.active, deadline: nil)
        model.tick()
        let statusURL = environment.sessions.last!.url.appendingPathComponent("status.json")
        try FileManager.default.removeItem(at: statusURL)
        environment.time += 35 * 24 * 60 * 60
        model.tick()
        try expect(model.phase == .active && model.deadline == nil, "A single missing snapshot must not end a long-running indefinite session")
        try environment.publish(.active, deadline: nil)
        environment.time += 9
        model.tick()
        try FileManager.default.removeItem(at: statusURL)
        environment.time += 2
        model.tick()
        try expect(model.phase == .active, "A successful read must reset the timeout")
        environment.time += 10
        model.tick()
        let control = try environment.sessions.last!.read("control.json", as: SessionControl.self)
        try expect(model.phase == .failed && control.stop && model.message?.key == "Could not read guardian state.",
            "Unreadable guardian status must time out and send stop")
        try expect(environment.helperRequests.count == 1, "Status-read timeout must not replay the helper request")
        print("PASS: unreadable guardian status times out with a durable stop")
    }

}

// No installed-daemon inspection or desktop interaction during model checks.
private func isolatedHelper(_ defaults: UserDefaults) -> PrivilegedHelperController {
    PrivilegedHelperController(defaults: defaults, inspectInstallation: { .init(state: .missing) },
        requestInformation: { _ in })
}

private extension SessionModelTests {
    static func helperReadinessGate() throws {
        let environment = try SessionTestEnvironment()
        environment.defaults.set(true, forKey: "useInstalledHelper")
        let manifest = HelperManifest(protocolVersion: HelperConstants.protocolVersion, ownerUID: getuid(),
            clientHash: String(repeating: "a", count: 40), helperHash: HelperBuildIdentity.cdHash,
            helperSHA256: HelperBuildIdentity.sha256)
        var reply: ((Result<HelperInformation, Error>) -> Void)?
        let helper = PrivilegedHelperController(defaults: environment.defaults,
            inspectInstallation: { .init(state: .ready, manifest: manifest) },
            requestInformation: { reply = $0 })
        let model = SessionModel(defaults: environment.defaults, operations: environment.operations, helper: helper)
        model.start()
        try expect(helper.checking && environment.sessions.isEmpty && environment.authorizationRequests.isEmpty,
                   "Starting must wait for the selected helper readiness check without silently requesting a password")
        reply?(.failure(WakecupError(message: "test unavailable")))
        model.start()
        try expect(helper.selected && !helper.usesHelper && model.waitingForPassword && environment.authorizationRequests == [false],
                   "An unavailable selected helper must permit explicit password fallback without forgetting intent")
        print("PASS: pending helper readiness blocks Start; failed check allows explicit password fallback")
    }
}

private extension SessionModelTests {
    static func helperStatusDoesNotRestartCheck() throws {
        let environment = try SessionTestEnvironment()
        environment.defaults.set(true, forKey: "useInstalledHelper")
        environment.installedHelper = true
        let manifest = HelperManifest(protocolVersion: HelperConstants.protocolVersion, ownerUID: getuid(),
            clientHash: String(repeating: "a", count: 40), helperHash: HelperBuildIdentity.cdHash,
            helperSHA256: HelperBuildIdentity.sha256)
        var replies: [(Result<HelperInformation, Error>) -> Void] = []
        let helper = PrivilegedHelperController(defaults: environment.defaults,
            inspectInstallation: { .init(state: .ready, manifest: manifest) },
            requestInformation: { replies.append($0) })
        let model = SessionModel(defaults: environment.defaults, operations: environment.operations, helper: helper)
        let automation = AutomationController(model: model, defaults: environment.defaults)
        automation.mcpEnabled = true
        let handshake = automation.receive(.init(request: .init(action: .status), viaMCP: true))
        func command(_ request: AutomationRequest) -> AutomationReply {
            automation.receive(.init(request: request, viaMCP: true, mcpSession: handshake.mcpSession))
        }

        let checking = command(.init(action: .helperStatus))
        try expect(checking.outcome == .completed && checking.status?.helperChecking == true && replies.count == 1,
                   "Reading status must report the check already in progress")
        replies[0](.success(HelperInformation(manifest: manifest, clientConfirmed: true)))
        let ready = command(.init(action: .helperStatus))
        try expect(ready.outcome == .completed && ready.status?.helperState == "ready"
                   && ready.status?.helperChecking == false && replies.count == 1,
                   "Reading status must report ready without restarting the helper check")

        let start = command(.init(action: .start, seconds: 90, closedLid: true))
        try expect(start.outcome == .pending && environment.helperRequests.count == 1,
                   "A closed-lid start must reach the helper immediately after reading status")
        print("PASS: reading MCP helper status reports the current check and never delays a subsequent start")
    }
}

private extension SessionTestEnvironment {
    func publishSettings(revision: UInt64, mode: PowerMode, threshold: Int,
                         deadline: TimeInterval?, error: String? = nil) throws {
        try sessions.last!.write(SessionStatus(phase: .active, helperPID: 4242, phaseChangedAt: time,
            deadline: deadline, ownsSleepChange: true, sleepRestored: false,
            bootID: "test-boot", settingsRevision: revision, settingsError: error, powerMode: mode,
            threshold: threshold), to: "status.json")
    }
}

private extension SessionModelTests {
    static func liveSettingsTests() throws {
        let cases: [(String, () throws -> Void)] = [
            ("live threshold", liveThresholdSafety),
            ("open-lid settings draft", openLidSettingsDraft),
            ("guardian acknowledgement", guardianSettingsAcknowledgement),
            ("settings timeout", guardianSettingsTimeout),
            ("remaining duration", remainingDurationApply),
            ("combined duration and power", combinedDurationAndPowerDraft),
            ("precise end time", preciseEndTime),
            ("mode restart", modeRestartPreservesDeadline),
            ("combined lid restart", combinedLidRestart),
            ("guardian exit", restartWaitsForGuardianExit),
            ("restart authorization refusal", restartAuthorizationRefusal),
            ("lid safety", modeChangeRequiresOpenLid),
            ("late heartbeat", lateHeartbeat),
            ("power during authorization", powerDuringRestart),
            ("authorization expiry", restartExpiryDuringAuthorization),
            ("restart stop", stopCancelsModeRestart)
        ]
        var failures: [String] = []
        for (name, test) in cases {
            do { try test(); print("PASS: live settings — " + name) }
            catch { failures.append(name + ": " + error.localizedDescription) }
        }
        guard failures.isEmpty else { throw WakecupError(message: failures.joined(separator: "\n")) }
    }

    static func liveThresholdSafety() throws {
        let saved = try SessionTestEnvironment()
        saved.defaults.set(90.0, forKey: "threshold")
        let restored = saved.model()
        try expect(restored.threshold == 90, "A saved high threshold must survive relaunch")
        restored.editThreshold(80)
        try expect(restored.threshold == 80 && saved.defaults.double(forKey: "threshold") == 80, "The idle model must persist thresholds above 50")
        let environment = try SessionTestEnvironment()
        environment.power = PowerState(onAC: false, percent: 40)
        let model = environment.model()
        model.editClosedLid(false)
        model.start()
        let originalDeadline = model.deadline
        for invalid in [9.0, 91, 20.5, Double.nan, Double.infinity] {
            model.editThreshold(invalid)
            try expect(model.phase == .active && model.threshold == 20 && model.deadline == originalDeadline
                && model.settingsMessage != nil, "Invalid thresholds must leave the running policy and timer unchanged")
        }
        model.editThreshold(30)
        model.applySettingsDraft()
        try expect(model.phase == .active && model.threshold == 30 && model.deadline == originalDeadline
            && !model.settingsApplying, "An open-lid threshold change must apply immediately without resetting time")
        model.editThreshold(50)
        model.applySettingsDraft()
        try expect(model.phase == .idle && !environment.assertionsActive && model.message?.arguments == ["заряд достиг порога 50%"],
            "Raising the live threshold above current charge must stop on that same change")
        try expect(environment.authorizationRequests.isEmpty && environment.helperRequests.isEmpty,
            "Open-lid settings must never request authorization")
    }

    static func openLidSettingsDraft() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.editClosedLid(false)
        model.start()
        defer { model.stop() }
        let originalDeadline = model.deadline
        let draftDate = model.currentDate.addingTimeInterval(240)
        model.editClosedLid(true)
        model.editAllowBattery(false)
        model.editThreshold(30)
        model.selectEndDate(draftDate)
        model.selectDisplayMode(.keepOn)
        environment.time += 12
        model.tick()
        try expect(model.canApplySettingsDraft && model.selectedEndDate == draftDate
            && model.selectedClosedLid && !model.selectedAllowBattery && model.selectedThreshold == 30
            && model.displayModeDraft == .keepOn && model.deadline == originalDeadline
            && !model.closedLid && model.allowBattery && model.threshold == 20 && model.displayMode == .mayTurnOff,
            "Editing and ticking must keep the draft separate from the running settings")
        model.discardSettingsDraft()
        try expect(!model.hasSettingsDraft && model.selectedEndDate == model.endDate
            && !model.selectedClosedLid && model.selectedAllowBattery && model.selectedThreshold == 20
            && model.displayModeDraft == nil, "Cancel must discard the whole draft")

        model.editAllowBattery(false)
        model.editThreshold(30)
        model.selectDisplayMode(.keepOn)
        model.setEndTimeInputInvalid(true)
        model.applySettingsDraft()
        try expect(!model.canApplySettingsDraft && model.allowBattery && model.threshold == 20
            && model.displayMode == .mayTurnOff, "Invalid time must block the entire batch")

        model.discardSettingsDraft()
        model.editAllowBattery(false)
        model.editThreshold(30)
        model.selectDisplayMode(.keepOn)
        model.applySettingsDraft()
        try expect(!model.hasSettingsDraft && !model.allowBattery && model.threshold == 30
            && model.displayMode == .keepOn && model.deadline == originalDeadline,
            "One Apply must update the power and display settings and preserve the untouched timer")
    }

    static func guardianSettingsAcknowledgement() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.start()
        try environment.publish(.active)
        model.tick()
        let files = environment.sessions.last!
        let originalConfig = try files.read("configuration.json", as: SessionConfiguration.self)
        let originalAssertions = environment.assertionDisplays
        model.selectDisplayMode(.keepOn)
        model.selectThermalStopLevel(.serious) { _ in }
        model.editThreshold(30)
        model.editAllowBattery(false)
        model.applySettingsDraft()
        let first = try files.read("control.json", as: SessionControl.self).update!
        try expect(model.settingsApplying && first.revision == 1 && first.threshold == 30 && first.powerMode == .ac
            && first.deadline == 4_600 && model.allowBattery && model.threshold == 20,
            "One request must carry both power edits and keep the confirmed policy until acknowledgement")
        try expect(model.displayMode == .mayTurnOff && environment.assertionDisplays == originalAssertions,
            "The display change must wait for the guardian")
        let stagedControl = try files.read("control.json", as: SessionControl.self)
        try expect(model.thermalStopLevel == .critical && model.selectedThermalStopLevel == .serious
                   && stagedControl.thermalStopLevel == nil,
                   "The thermal change must wait in the same draft while the guardian processes the request")
        try environment.publishSettings(revision: 0, mode: .battery, threshold: 20, deadline: 4_600)
        model.tick()
        try expect(model.settingsApplying && model.selectedThreshold == 30 && !model.selectedAllowBattery,
            "An older acknowledgement must not resolve the draft")
        try environment.publishSettings(revision: first.revision, mode: .battery, threshold: 20, deadline: 4_600,
            error: PowerRestriction.invalidThreshold.reason)
        model.tick()
        try expect(!model.settingsApplying && model.allowBattery && model.threshold == 20 && model.settingsMessage != nil
            && model.phase == .active && model.deadline == 4_600 && model.hasSettingsDraft,
            "A rejected update must show the error and retain the draft with the confirmed policy still effective")
        try expect(model.displayMode == .mayTurnOff && model.displayModeDraft == .keepOn
            && environment.assertionDisplays == originalAssertions, "Rejection must leave the display change unapplied")
        try expect(model.thermalStopLevel == .critical && model.selectedThermalStopLevel == .serious,
                   "Rejecting the request must preserve the applied thermal cutoff and keep the draft")
        model.editAllowBattery(true)
        model.editThreshold(35)
        model.applySettingsDraft()
        let retry = try files.read("control.json", as: SessionControl.self).update!
        try environment.publishSettings(revision: retry.revision, mode: .battery, threshold: 35, deadline: 4_600)
        model.tick()
        try expect(retry.revision == 2 && !model.settingsApplying && model.settingsMessage == nil
            && model.threshold == 35 && environment.defaults.double(forKey: "threshold") == 35,
            "A later accepted revision must clear the error and persist the effective setting")
        try expect(!model.hasSettingsDraft && model.displayMode == .keepOn
            && environment.assertionDisplays == originalAssertions + [true],
            "An accepted revision must apply the staged display change once")
        let appliedControl = try files.read("control.json", as: SessionControl.self)
        try expect(model.thermalStopLevel == .serious && appliedControl.thermalStopLevel == .serious
                   && appliedControl.update == retry, "Applying the cutoff must preserve the acknowledged control update")
        try expect(try files.read("configuration.json", as: SessionConfiguration.self) == originalConfig,
            "Live settings must leave immutable guardian configuration unchanged")
        try expect(environment.authorizationRequests == [false] && environment.helperRequests.isEmpty
            && environment.sessions.count == 1, "Live policy changes must not restart or reauthorize the guardian")
        model.stop()
    }

    static func guardianSettingsTimeout() throws {
        try expectGuardianSettingsTimeout(replyArrivedBeforeNextTick: false)
        try expectGuardianSettingsTimeout(replyArrivedBeforeNextTick: true)
    }

    static func expectGuardianSettingsTimeout(replyArrivedBeforeNextTick: Bool) throws {
        let environment = try SessionTestEnvironment()
        environment.installedHelper = true
        let model = environment.model()
        model.start()
        try environment.publish(.active)
        model.tick()
        model.editThreshold(30)
        model.selectDisplayMode(.keepOn)
        model.applySettingsDraft()
        environment.time += 9
        if replyArrivedBeforeNextTick {
            try environment.publishSettings(revision: 1, mode: .battery, threshold: 30, deadline: 6_000)
        } else {
            try environment.publish(.active)
        }
        model.tick()
        try expect(model.phase == .stopping && environment.assertionsActive
            && model.threshold == 20 && model.deadline == 4_600 && model.displayMode == .mayTurnOff,
            "The timeout must request a safe stop before accepting a late acknowledgement or applying its display change")
        try expect(try environment.sessions.last!.read("control.json", as: SessionControl.self).stop,
            "Settings timeout must persist the stop request")
        try expect(environment.helperRequests.count == 1 && environment.authorizationRequests.isEmpty,
            "Settings acknowledgement timeout must never replay a privileged start")
        try environment.publishSettings(revision: 1, mode: .battery, threshold: 30, deadline: nil)
        model.tick()
        try expect(model.phase == .stopping && model.threshold == 20
            && model.settingsMessage?.key == "Could not confirm the new settings.",
            "A late acknowledgement must not overwrite the settings or erase the error while stopping")
        try environment.publish(.stopped, restored: true)
        model.tick()
        try expect(model.phase == .idle && model.message == nil && !model.showsSettingsActions
            && model.settingsMessage?.key == "Could not confirm the new settings.",
            "A settings acknowledgement failure must remain in the footer after the stop")
        environment.power = PowerState(onAC: false, percent: 25)
        model.tick()
        try expect(model.threshold == 20 && model.startPowerRestriction == nil
            && environment.defaults.double(forKey: "threshold") == 20,
            "An unconfirmed threshold must not affect the next session")
    }

    static func remainingDurationApply() throws {
        for closedLid in [false, true] {
            let environment = try SessionTestEnvironment()
            let model = environment.model()
            model.editClosedLid(closedLid)
            model.start()
            if closedLid { try environment.publish(.active); model.tick() }
            let files = environment.sessions.last
            environment.time = 1_061
            if closedLid { try environment.publish(.active) }
            model.tick()
            try expect(model.selectedEndDate == model.endDate && !model.durationEditDirty && model.deadline == 4_600,
                "Untouched duration fields must follow the remaining time without changing the deadline")
            let draft = model.currentDate.addingTimeInterval(159)
            model.selectEndDate(draft)
            environment.time = 1_100
            if closedLid { try environment.publish(.active) }
            model.tick()
            try expect(model.durationEditDirty && model.selectedEndDate == draft && model.deadline == 4_600,
                "Editing and ticks must preserve a dirty duration draft without applying it")
            model.applySettingsDraft()
            if let files {
                let update = try files.read("control.json", as: SessionControl.self).update!
                try expect(update.deadline == 1_220 && model.settingsApplying && model.deadline == 4_600,
                    "Duration Apply must send remaining time from Apply and wait for the acknowledged deadline")
                try environment.publishSettings(revision: update.revision, mode: .battery, threshold: 20, deadline: 1_220)
                model.tick()
            }
            try expect(model.deadline == 1_220 && model.remaining == 120 && !model.durationEditDirty,
                "Acknowledged duration Apply must replace the active remaining duration")
            environment.time = 1_161
            if let files {
                let revision = try files.read("control.json", as: SessionControl.self).update!.revision
                try environment.publishSettings(revision: revision, mode: .battery, threshold: 20, deadline: 1_220)
            }
            model.tick()
            try expect(model.selectedEndDate == model.endDate && !model.durationEditDirty,
                "After Apply the untouched editor must resume following remaining time")
            model.selectEndTimePreset(0)
            try expect(model.durationEditDirty && model.deadline == 1_220, "Selecting infinity must remain a draft until Apply")
            model.applySettingsDraft()
            if let files {
                let update = try files.read("control.json", as: SessionControl.self).update!
                try expect(update.deadline == nil, "Infinity Apply must encode an absent deadline")
                try environment.publishSettings(revision: update.revision, mode: .battery, threshold: 20, deadline: nil)
                model.tick()
            }
            try expect(model.deadline == nil && model.selectedEndDate == nil && !model.durationEditDirty, "Infinity must become effective after Apply")
            model.selectEndDate(model.currentDate.addingTimeInterval(60))
            model.applySettingsDraft()
            if let files {
                let update = try files.read("control.json", as: SessionControl.self).update!
                try environment.publishSettings(revision: update.revision, mode: .battery, threshold: 20, deadline: 1_221)
                model.tick()
            }
            try expect(model.deadline == 1_221 && !model.durationEditDirty, "An infinite session must accept a finite remaining-time replacement")
            try expect(environment.authorizationRequests.count == (closedLid ? 1 : 0) && environment.sessions.count == (closedLid ? 1 : 0),
                "All duration replacements must preserve the running session and authorization count")
            model.stop()
        }
    }

    static func combinedDurationAndPowerDraft() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.start()
        try environment.publish(.active)
        model.tick()
        model.selectEndTimePreset(180)
        model.editThreshold(35)
        model.applySettingsDraft()
        let files = environment.sessions.last!
        let update = try files.read("control.json", as: SessionControl.self).update!
        try expect(update.revision == 1 && update.threshold == 35 && update.deadline == 15_400,
            "One Apply must send the new timer and threshold in the same revision")
        model.selectEndDate(model.currentDate.addingTimeInterval(660))
        model.editThreshold(40)
        model.applySettingsDraft()
        try expect(try files.read("control.json", as: SessionControl.self).update == update,
            "Edits while waiting for the helper must not send a second request")
        try environment.publishSettings(revision: update.revision, mode: .battery, threshold: 35, deadline: 15_400)
        model.tick()
        try expect(model.deadline == 15_400 && model.threshold == 35 && !model.settingsApplying && !model.hasSettingsDraft,
            "Acknowledgement must make both settings effective and close the draft")
        let savedData = environment.defaults.data(forKey: "endTimeChoice")!
        let saved = try JSONDecoder().decode(EndTimeSelection.Choice.self, from: savedData)
        guard case .preset(.threeHours, date: nil) = saved else {
            throw WakecupError(message: "Only the acknowledged preset must be persisted")
        }
        model.stop()
    }

    static func modeRestartPreservesDeadline() throws {
        for sourceClosed in [false, true] {
            for infinite in [false, true] {
                let environment = try SessionTestEnvironment()
                let model = environment.model()
                let automation = AutomationController(model: model, defaults: environment.defaults)
                automation.mcpEnabled = true
                let statusRequest = AutomationRequest(action: .status)
                let grant = automation.receive(.init(request: statusRequest, viaMCP: true)).mcpSession
                func statuses() -> [AutomationStatus?] {
                    [
                        automation.receive(.init(request: statusRequest, viaMCP: false)).status,
                        automation.receive(.init(request: statusRequest, viaMCP: true, mcpSession: grant)).status
                    ]
                }
                model.editClosedLid(sourceClosed)
                model.selectEndTimePreset(infinite ? 0 : 60)
                model.start()
                if sourceClosed { try environment.publish(.active, deadline: infinite ? nil : 4_600); model.tick() }
                let oldFiles = environment.sessions.last
                let originalDeadline = model.deadline
                environment.time += 7
                if infinite {
                    let request = AutomationRequest(action: .configure, closedLid: !sourceClosed)
                    let reply = automation.receive(.init(request: request, viaMCP: sourceClosed, mcpSession: grant))
                    try expect(reply.outcome == .pending && reply.status?.closedLid == sourceClosed,
                               "Configure must return the applied mode while the replacement is pending")
                } else {
                    model.editClosedLid(!sourceClosed)
                    model.applySettingsDraft()
                }
                try expect(model.isRestarting && model.deadline == originalDeadline && environment.assertionsActive
                    && environment.assertionStops == 0, "Internal mode restart must retain the exact deadline and assertions throughout handoff")
                try expect(model.selectedClosedLid == !sourceClosed && environment.defaults.bool(forKey: "closedLid") == sourceClosed
                           && statuses().allSatisfy { $0?.closedLid == sourceClosed && $0?.settingsOperation?.outcome == .pending },
                           "The pending selection is visible in the panel while both APIs and preferences keep the applied mode")
                if sourceClosed {
                    try expect(model.phase == .stopping && environment.sessions.count == 1,
                        "Leaving closed-lid mode must await restoration before creating a replacement")
                    try expect(try oldFiles?.read("control.json", as: SessionControl.self).stop == true,
                        "Leaving closed-lid mode must persist stop for the old guardian")
                    try environment.publish(.stopped, restored: true, deadline: originalDeadline)
                    model.tick()
                } else {
                    try expect(model.phase == .authorizing && model.waitingForPassword,
                        "Entering closed-lid mode must use one explicit authorization")
                    environment.time += 9
                    environment.authorizationReplies[0](CommandOutput(status: 0, text: ""))
                    try environment.publish(.active, deadline: originalDeadline)
                    model.tick()
                }
                try expect(environment.sessions.count == 1 && model.closedLid == !sourceClosed
                    && model.deadline == originalDeadline
                    && model.phase == .active && !model.isRestarting && environment.assertionsActive
                    && environment.assertionStops == 0,
                    "Both restart directions must preserve finite or infinite time, including handoff/authorization latency")
                try expect((model.deadline == nil) == infinite && environment.authorizationRequests == [false],
                    "Infinity must stay infinite and mode handoff must request authorization only for the closed-lid launch")
                try expect(environment.defaults.bool(forKey: "closedLid") == !sourceClosed
                           && statuses().allSatisfy { $0?.closedLid == !sourceClosed && $0?.settingsOperation?.outcome == .completed },
                           "Both APIs and preferences must show the new mode once the replacement is active")
                if !sourceClosed {
                    let replacement = try environment.sessions.last!.read("configuration.json", as: SessionConfiguration.self)
                    try expect(replacement.absoluteDeadline == originalDeadline && (replacement.duration == nil) == infinite,
                               "Closed-lid launch must pass the same deadline to the guardian")
                }
                if sourceClosed {
                    environment.authorizationReplies[0](CommandOutput(status: 1, text: "-128"))
                    try expect(model.phase == .active && !model.closedLid, "A stale old guardian authorization reply must not cancel the replacement session")
                }
                model.stop()
            }
        }
    }

    static func combinedLidRestart() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.editClosedLid(false)
        model.start()
        defer { model.stop() }
        let originalDeadline = model.deadline
        let deadline = environment.time + 40 * 60
        model.editClosedLid(true)
        model.editThreshold(26)
        model.selectEndDate(model.currentDate.addingTimeInterval(40 * 60))
        model.selectDisplayMode(.keepOn)
        model.applySettingsDraft()

        let configuration = try environment.sessions.last!.read("configuration.json", as: SessionConfiguration.self)
        try expect(configuration.absoluteDeadline == deadline && configuration.threshold == 26,
            "The replacement guardian must start with the proposed timer and power policy")
        try expect(model.isRestarting && model.deadline == originalDeadline && model.displayMode == .mayTurnOff
            && environment.assertionDisplays == [false], "Authorization must not apply the new timer or display mode")
        try environment.publish(.active, deadline: deadline)
        model.tick()
        try expect(model.phase == .active && !model.isRestarting && model.closedLid && model.deadline == deadline
            && model.threshold == 26 && model.displayMode == .keepOn && !model.hasSettingsDraft
            && environment.assertionDisplays.last == true && environment.assertionDisplays.filter { $0 }.count == 1,
            "Only a successful lid restart may apply the combined draft")
    }

    static func restartWaitsForGuardianExit() throws {
        for timeout in [false, true] {
            let environment = try SessionTestEnvironment()
            environment.installedHelper = true
            let model = environment.model()
            model.start()
            try environment.publish(.active)
            model.tick()
            environment.guardianRunning = true
            model.editClosedLid(false)
            model.applySettingsDraft()
            try environment.publish(.stopped, restored: true)
            model.tick()
            try expect(model.isRestarting && model.phase == .stopping && environment.sessions.count == 1
                && environment.assertionsActive, "Restored status alone must not restart while the prior guardian still exists")
            environment.time += timeout ? 6 : 4
            model.tick()
            if timeout {
                try expect(model.phase == .failed && !model.isRestarting && model.closedLid && environment.sessions.count == 1
                    && !environment.assertionsActive && !model.needsRecovery,
                    "Guardian exit timeout must stop safely without creating another session or losing restoration confirmation")
                let automation = AutomationController(model: model, defaults: environment.defaults)
                let status = automation.receive(.init(request: .init(action: .status), viaMCP: false)).status
                try expect(status?.phase == "failed" && status?.endTime == nil && status?.remainingSeconds == nil,
                           "A failed handoff must not report a timer that no longer runs")
                try expect(model.message == nil && !model.showsSettingsActions
                    && model.settingsMessage?.key == "The previous guardian has not exited. Wakecup could not apply the change.",
                    "A restart timeout must show its specific error only in the footer")
            } else {
                try expect(model.isRestarting && environment.sessions.count == 1, "Guardian-exit wait must remain pending within its timeout")
                environment.guardianRunning = false
                model.tick()
                try expect(model.phase == .active && !model.closedLid && !model.isRestarting
                    && environment.sessions.count == 1 && environment.assertionStops == 0,
                    "Confirmed guardian exit must complete handoff without dropping assertions")
                model.stop()
            }
            try expect(environment.helperRequests.count == 1 && environment.authorizationRequests.isEmpty,
                "Waiting for guardian exit must not retry privileged starts")
        }
    }

    static func restartAuthorizationRefusal() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.editClosedLid(false)
        model.start()
        model.editClosedLid(true)
        model.applySettingsDraft()
        environment.authorizationReplies[0](CommandOutput(status: 1, text: "cancelled (-128)"))
        try expect(model.phase == .idle && !model.closedLid && !model.isRestarting
            && model.message == nil && !model.showsSettingsActions
            && model.settingsMessage?.key == "Request cancelled. The session was not started.",
            "Cancelling authorization during Apply must report the outcome only in the footer")
    }

    static func modeChangeRequiresOpenLid() throws {
        for sourceClosed in [false, true] {
            for lid: Bool? in [true, nil] {
                let environment = try SessionTestEnvironment()
                environment.lidIsClosed = lid
                let model = environment.model()
                model.editClosedLid(sourceClosed)
                model.start()
                if sourceClosed { try environment.publish(.active); model.tick() }
                model.editClosedLid(!sourceClosed)
                model.applySettingsDraft()
                try expect(model.phase == .active && model.closedLid == sourceClosed && !model.isRestarting
                    && model.settingsMessage?.key == "Open the lid before changing closed-lid mode."
                    && environment.sessions.count == (sourceClosed ? 1 : 0) && environment.assertionsActive,
                    "Closed or unknown lid state must block either internal mode transition")
                try expect(environment.authorizationRequests.count == (sourceClosed ? 1 : 0),
                    "Blocked lid transition must not launch another authorization")
                model.editClosedLid(sourceClosed)
                try expect(!model.hasSettingsDraft && model.settingsMessage == nil,
                    "Returning the switch to its applied value must clear the obsolete draft error")
                model.editClosedLid(!sourceClosed)
                model.applySettingsDraft()
                model.stop()
                if sourceClosed { try environment.publish(.stopped, restored: true); model.tick() }
                try expect(!model.hasSettingsDraft && model.settingsMessage == nil,
                    "Stopping with an unapplied draft must clear its error")

            }
        }
    }

    static func lateHeartbeat() throws {
        let status = SessionStatus(phase: .active)
        var heartbeat = GuardianHeartbeat()
        try expect(heartbeat.beginProbe(at: 100), "First probe")
        heartbeat.completeProbe(responsive: true, at: 100)
        try expect(heartbeat.beginProbe(at: 120) && heartbeat.isResponding(status, at: 120),
                   "A delayed tick must wait for the in-flight response")
        heartbeat.completeProbe(responsive: true, at: 121)
        try expect(heartbeat.isResponding(status, at: 122), "Successful response must refresh liveness")
        try expect(heartbeat.beginProbe(at: 140) && heartbeat.isResponding(status, at: 140) && !heartbeat.isResponding(status, at: 142),
                   "A blocked probe must not keep the session alive forever")
        heartbeat.completeProbe(responsive: false, at: 142)
        try expect(!heartbeat.isResponding(status, at: 142), "No grace after failure")
        try expect(heartbeat.beginProbe(at: 144) && !heartbeat.isResponding(status, at: 144),
                   "Repeated probes cannot extend the same stale sample")
        heartbeat.completeProbe(responsive: true, at: 145)
        try expect(heartbeat.beginProbe(at: 149) && heartbeat.isResponding(status, at: 170),
                   "Let a callback queued behind a main-thread stall run before stopping")
        heartbeat.completeProbe(responsive: true, at: 170)
        try expect(heartbeat.isResponding(status, at: 171), "A queued fresh reply must restore normal monitoring")
    }

    static func powerDuringRestart() throws {
        for battery in [true, false] {
            let env = try SessionTestEnvironment()
            let model = env.model()
            model.editClosedLid(false)
            model.editAllowBattery(battery)
            model.start()
            model.editClosedLid(true)
            model.applySettingsDraft()
            try expect(model.isRestarting && env.assertionsActive, "Hold sleep prevention while waiting for authorization")
            env.power = PowerState(onAC: false, percent: battery ? 20 : 80)
            model.tick()
            try expect(!model.isRestarting && !env.assertionsActive && env.authorizationCancellations == 1,
                       "Power restriction during handoff must release sleep prevention immediately")
            try expect(try env.sessions.last!.read("control.json", as: SessionControl.self).stop, "Persist cancellation")
            try env.publish(.active)
            env.authorizationReplies[0](CommandOutput(status: 0, text: ""))
            model.tick()
            try expect(model.phase == .stopping && !env.assertionsActive, "Late authorization must not restore the session")
            try env.publish(.stopped, restored: true)
            model.tick()
            let reason: PowerRestriction = battery ? .lowCharge(20) : .chargerRequired
            try expect(model.phase == .idle && model.message?.arguments == [reason.reason], "Preserve the power stop reason")
        }
    }

    static func restartExpiryDuringAuthorization() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.editClosedLid(false)
        model.selectEndDate(model.currentDate.addingTimeInterval(60))
        model.start()
        environment.time = 1_050
        model.editClosedLid(true)
        model.applySettingsDraft()
        let replacement = try environment.sessions.last!.read("configuration.json", as: SessionConfiguration.self)
        try expect(replacement.absoluteDeadline == 1_060 && model.isRestarting,
            "Authorization must carry the original continuous-clock deadline")
        environment.time = 1_061
        model.tick()
        try expect(!model.isRestarting && model.phase == .stopping && !model.closedLid
            && environment.authorizationCancellations == 1,
            "Expiry during authorization must cancel restart and stop the pending guardian")
        try expect(try environment.sessions.last!.read("control.json", as: SessionControl.self).stop,
            "Expired restart must durably prevent guardian activation")
        try environment.publish(.active, deadline: 1_060)
        environment.authorizationReplies[0](CommandOutput(status: 1, text: "cancelled (-128)"))
        model.tick()
        try expect(model.phase == .stopping && environment.sessions.count == 1,
            "Late authorization or active status must never revive an expired restart")
        try environment.publish(.stopped, restored: true, deadline: 1_060)
        model.tick()
        try expect(model.phase == .idle && !environment.assertionsActive
            && model.message?.key == "The Wakecup timer ended. “Keep awake with lid closed” was not changed." && environment.authorizationRequests == [false],
            "A late authorization cancellation must preserve the reason the lid setting was not applied")
    }

    static func stopCancelsModeRestart() throws {
        for sourceClosed in [false, true] {
            let environment = try SessionTestEnvironment()
            let model = environment.model()
            model.editClosedLid(sourceClosed)
            model.start()
            if sourceClosed { try environment.publish(.active); model.tick() }
            model.editClosedLid(!sourceClosed)
            model.applySettingsDraft()
            model.stop()
            try expect(!model.isRestarting && model.closedLid == sourceClosed && model.phase == .stopping,
                "Manual Stop must cancel either pending mode restart and restore the previous preference")
            try environment.publish(.stopped, restored: true)
            model.tick()
            if !sourceClosed { environment.authorizationReplies[0](CommandOutput(status: 0, text: "")) }
            try expect(model.phase == .idle && !environment.assertionsActive
                && environment.sessions.count == 1
                && environment.authorizationRequests == [false],
                "Stopping during restart must never start or revive a replacement after restoration")
        }
    }
}

private extension SessionModelTests {
    static func preciseEndTime() throws {
        let environment = try SessionTestEnvironment()
        let model = environment.model()
        model.editClosedLid(false); model.selectEndTimePreset(60); model.start()
        environment.time += 0.25 // The UI can render between clock ticks.
        let expected = model.currentDate.addingTimeInterval(model.deadline! - environment.time)
        try expect(abs(model.endDate!.timeIntervalSince(expected)) < 0.05,
                   "The end time must use the authoritative clock without rounding remaining seconds")
        model.stop()
    }
}

private extension SessionModelTests {
    static func restartUsesRestoredDisplayMode() throws {
        for delayed in [false, true] {
            let env = try SessionTestEnvironment()
            var ops = env.operations
            var restored: ((Result<Bool, Error>) -> Void)?
            ops.enterBacklight = { _, complete in complete(.success(()), true) }
            ops.restoreBacklight = { _, complete in restored = complete }
            let model = SessionModel(defaults: env.defaults, operations: ops, helper: isolatedHelper(env.defaults))
            try model.setDisplayShortcut(.init(functionNumber: 1, modifiers: DisplayShortcut.command))
            model.editClosedLid(false)
            model.selectDisplayMode(.backlightOff)
            model.start()
            env.time += 11
            model.tick()
            try expect(model.isBacklightOff, "Start with a dark screen")
            model.editClosedLid(true)
            model.applySettingsDraft()
            try expect(model.waitingForPassword, "The handoff must wait for authorization")
            model.restoreBrightness()
            if !delayed { restored?(.success(true)) }
            try env.publish(.active)
            model.tick()
            if delayed { restored?(.success(true)) }
            try expect(model.phase == .active && model.displayMode == .mayTurnOff && !model.isBacklightOff
                       && env.assertionDisplays.last == false, "Restoring brightness across authorization must allow display sleep")
        }
    }

    static func coordinatedSettings() throws {
        let env = try SessionTestEnvironment()
        let model = env.model()
        model.editClosedLid(false)
        model.start()
        var snapshots: [Double] = []
        model.statusDidChange = { [weak model] in
            if let model { snapshots.append(model.threshold) }
        }
        try model.applySettings(endTime: .duration(seconds: 600), closedLid: nil, allowBattery: nil,
                                threshold: 35, displayMode: nil, starting: false)
        try expect(snapshots == [35] && model.remaining == 600 && env.defaults.double(forKey: "threshold") == 35,
                   "Only the final applied settings may be announced")
    }
}
