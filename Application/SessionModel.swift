import Foundation
import ServiceManagement
import Combine

final class SessionModel: ObservableObject {
    @Published var phase: AppSessionPhase = .idle {
        didSet {
            if phase != oldValue {
                dismissHelperChangeError()
                pendingDisplayModeSelection = nil
                thermalSelectionRequest = nil
            }
            display.setShortcutSessionActive(phase == .active)
        }
    }
    struct OperationNotice {
        let sequence: Int
        let message: SessionMessage
    }

    private var noticeSequence = 0
    private var stopNotice: (sequence: Int, reason: SessionMessage?, includesSettingsResult: Bool)?
    var sessionNotice: OperationNotice? {
        guard let stopNotice else { return nil }
        let text: SessionMessage?
        if stopNotice.includesSettingsResult, case .partiallyApplied(let issue) = settingsResult {
            text = stopNotice.reason?.appending(issue) ?? issue
        } else {
            text = stopNotice.reason
        }
        return text.map { OperationNotice(sequence: stopNotice.sequence, message: $0) }
    }
    private(set) var settingsNotice: OperationNotice?
    private(set) var displayNotice: OperationNotice?
    @Published private(set) var loginError: OperationNotice?
    @Published private(set) var helperChangeError: OperationNotice?

    func dismissHelperChangeError() {
        if helperChangeError != nil { helperChangeError = nil }
    }

    private func operationNotice(_ message: SessionMessage?) -> OperationNotice? {
        guard let message else { return nil }
        noticeSequence += 1
        return OperationNotice(sequence: noticeSequence, message: message)
    }

    private func setSessionNotice(_ reason: SessionMessage?, includesSettingsResult: Bool = false) {
        guard reason != nil || includesSettingsResult else {
            stopNotice = nil
            return
        }
        noticeSequence += 1
        stopNotice = (noticeSequence, reason, includesSettingsResult)
    }

    @Published var message: SessionMessage? {
        didSet { setSessionNotice(message) }
    }
    @Published var now: TimeInterval
    @Published var power: PowerState?
    @Published private var options: SessionOptions {
        didSet { options.save(to: defaults) }
    }
    var closedLid: Bool { options.closedLid }
    var allowBattery: Bool { options.power.allowBattery }
    var threshold: Double { options.power.threshold }
    private var currentPowerSettings: SessionPowerSettings { options.power }

    private let display: DisplayModeController
    var displayMode: DisplayMode { display.mode }
    var isDisplayTransitioning: Bool { display.transitioning }
    var displayShortcut: DisplayShortcut? { display.shortcut }
    var isBacklightOff: Bool { display.isBacklightOff }
    var keepDisplayOn: Bool { display.mode.keepsDisplayOn }
    var displayControlError: SessionMessage? { display.error ?? display.shortcutRegistrationError }
    var displayShortcutRegistrationError: SessionMessage? { display.shortcutRegistrationError }
    var priorityStopMessage: SessionMessage? {
        if needsRecovery && !busy { return message }
        guard let message, message.cause == .thermalStop else { return nil }
        return isBacklightOff ? display.error ?? message : message
    }
    var backlightCountdown: Int? {
        guard phase == .active, !isRestarting, !settingsApplying, settingsMessage == nil else { return nil }
        return display.countdownSeconds(at: operations.now())
    }
    private var editingDisplayShortcut = false
    private var pendingDisplayModeSelection: UUID?
    var canChangeDisplayMode: Bool { canEditSettingsDraft && !display.transitioning }
    var canChangeDisplayShortcut: Bool { canChangeDisplayMode && !isBacklightOff }

    @Published private var draft = SessionSettingsDraft()
    var durationEditDirty: Bool { draft.time.dirty }
    var endTimeInputInvalid: Bool { draft.time.invalid }
    var displayModeDraft: DisplayMode? { draft.display }
    @Published private(set) var endTimeReplacementID: UUID?
    enum SettingsSource { case panel, automation, reminder }
    // Keep the source until the final stop reason is known, even after the revision is cancelled.
    @Published private var liveSettingsSource: SettingsSource?
    private var applyingLiveSettings: Bool {
        liveSettingsSource != nil && pendingError?.cause != .thermalStop
    }
    @Published private var displaySettingsApplying = false
    var settingsApplying: Bool { applyingLiveSettings || displaySettingsApplying }
    var selectedThermalStopLevel: ThermalStopLevel { draft.thermal?.level ?? thermalStopLevel }
    var closedLidChangeBlocked: Bool {
        phase == .active && draft.closedLid != nil && draft.lidIsClosed != false
    }
    var draftPowerRestriction: PowerRestriction? {
        guard phase == .active, draft.closedLid != nil else { return nil }
        return powerRestriction(power, mode: selectedAllowBattery ? .battery : .ac, threshold: Int(selectedThreshold))
    }
    var selectedClosedLid: Bool { draft.closedLid ?? restartRequest?.closedLid ?? closedLid }
    var selectedAllowBattery: Bool { draft.power?.allowBattery ?? allowBattery }
    var selectedThreshold: Double { draft.power?.threshold ?? threshold }
    var hasSettingsDraft: Bool { draft.hasChanges }
    var showsSettingsActions: Bool { hasSettingsDraft && (phase == .active || isRestarting) }
    var canApplySettingsDraft: Bool {
        canSubmitSettingsDraft && !closedLidChangeBlocked && draftPowerRestriction == nil
    }
    private var canSubmitSettingsDraft: Bool {
        phase == .active && hasSettingsDraft && canEditSettingsDraft && durationInputIsValid && !display.transitioning
    }
    var canEditSettingsDraft: Bool { canEditSessionSettings && !settingsApplying }
    @Published private(set) var settingsMessage: SessionMessage? {
        didSet { settingsNotice = operationNotice(settingsMessage) }
    }
    var isRestarting: Bool { restartRequest != nil }
    @Published private(set) var thermalStopLevel: ThermalStopLevel = .critical
    let timerPreferences: TimerPreferences
    @Published var showInMenuBar = true { didSet { defaults.set(showInMenuBar, forKey: "showInMenuBar"); statusDidChange?() } }
    @Published private(set) var loginEnabled = false
    @Published private(set) var loginNeedsApproval = false
    @Published private(set) var needsRecovery = false
    @Published private(set) var deadline: TimeInterval?

    private let helper: PrivilegedHelperController
    private var helperObservation: AnyCancellable?
    private var displayObservation: AnyCancellable?
    private var displayErrorObservation: AnyCancellable?
    private var usingInstalledHelper = false
    var waitingForPassword: Bool { phase == .authorizing && !usingInstalledHelper }
    var canSelectHelperMode: Bool { !installingUpdate && !statusPhase.showsProgress && !isRestarting && !helper.working }
    var canEditSessionSettings: Bool { !installingUpdate && !statusPhase.showsProgress && !isRestarting && !needsRecovery && !helper.working }
    var canChangeClosedLid: Bool { canEditSettingsDraft && !display.transitioning }
    var canChangeHelper: Bool { !busy && canSelectHelperMode && !needsRecovery }

    enum HelperInstallationAction {
        case install, update, remove

        var sessionRestriction: SessionMessage {
            switch self {
            case .install: return "Stop the Wakecup session to install the helper."
            case .update: return "Stop the Wakecup session to update the helper."
            case .remove: return "Stop the Wakecup session to remove the helper."
            }
        }
    }

    private static let helperChanged: SessionMessage = "The helper status changed. Reopen the helper settings."
    private static let helperBusy: SessionMessage = "The helper can’t be changed right now. Try again shortly."

    private func helperRestriction(for action: HelperInstallationAction) -> SessionMessage? {
        guard !canChangeHelper else { return nil }
        if phase == .active { return action.sessionRestriction }
        if needsRecovery { return "Stop Wakecup and restore normal sleep before changing the helper." }
        return Self.helperBusy
    }

    var helperStatus: HelperStatus {
        HelperStatus(state: helper.state, selected: helper.selected, working: helper.working,
                     checking: helper.checking, detail: helper.detail, installationError: helper.installationError,
                     updateRequired: helper.selected && helper.updatePending)
    }

    var helperStatuses: AnyPublisher<HelperStatus, Never> {
        // The controller sends will-change notifications. Read the full status
        // after its synchronous transition has completed.
        helper.objectWillChange
            .receive(on: DispatchQueue.main)
            .compactMap { [weak self] in self?.helperStatus }
            .prepend(helperStatus)
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    func refreshHelperStatus() { helper.refresh() }

    func prepareHelperSettings() -> HelperStatus? {
        dismissHelperChangeError()
        guard canSelectHelperMode else { return nil }
        refreshHelperStatus()
        return helperStatus
    }

    private func helperInstallationIssue(_ action: HelperInstallationAction) -> SessionMessage? {
        if let issue = helperRestriction(for: action) { return issue }
        refreshHelperStatus()
        guard helper.installed == (action != .install) else {
            return helper.installed ? "The helper is already installed. Use update." : "The helper is not installed."
        }
        return nil
    }

    func prepareHelperRemoval() -> Bool {
        helperChangeError = operationNotice(helperInstallationIssue(.remove))
        return helperChangeError == nil
    }

    // An absent helper needs the setup dialog. An installed helper can update directly.
    func updateHelperOrPrepareSetup(beforeAuthorization: () -> Void,
                                    onFailure: @escaping (String) -> Void) -> HelperStatus? {
        dismissHelperChangeError()
        if let issue = helperRestriction(for: helper.installed ? .update : .install) {
            helperChangeError = operationNotice(issue)
            return nil
        }
        refreshHelperStatus()
        guard helper.installed else { return helperStatus }
        beginHelperInstallation(.update, beforeAuthorization: beforeAuthorization, onFailure: onFailure)
        return nil
    }

    func canSetHelperMode(_ enabled: Bool) -> Bool { canSelectHelperMode && (!enabled || helper.state == .ready) }

    @discardableResult
    func setHelperMode(_ enabled: Bool) -> SessionOperationResult {
        guard canSetHelperMode(enabled) else { return .rejected("The requested helper mode is unavailable.") }
        helper.select(enabled)
        return .completed
    }

    func applyHelperSettings(expected: HelperStatus, allowInstallationChanges: Bool,
                             beforeAuthorization: () -> Void, onFailure: @escaping (String) -> Void) {
        if expected.state == .ready {
            guard let current = prepareHelperSettings() else {
                helperChangeError = operationNotice(Self.helperBusy)
                return
            }
            guard current.state == .ready, current.selected == expected.selected else {
                helperChangeError = operationNotice(Self.helperChanged)
                return
            }
            setHelperMode(!expected.selected)
        } else if allowInstallationChanges {
            changeHelperInstallation(expected.installed ? .update : .install, expected: expected.state,
                                     beforeAuthorization: beforeAuthorization, onFailure: onFailure)
        }
    }

    // Dialogs can outlive their snapshot. Report preflight failures in the panel.
    // Once authorization begins, the existing failure dialog owns installer errors.
    func changeHelperInstallation(_ action: HelperInstallationAction, expected: HelperStatus.State? = nil,
                                  beforeAuthorization: () -> Void, onFailure: @escaping (String) -> Void) {
        helperChangeError = operationNotice(helperInstallationIssue(action))
        guard helperChangeError == nil else { return }
        if let expected, helper.state != expected {
            helperChangeError = operationNotice(Self.helperChanged)
            return
        }
        beginHelperInstallation(action, beforeAuthorization: beforeAuthorization, onFailure: onFailure)
    }

    func changeHelperInstallation(_ action: HelperInstallationAction) -> SessionOperationResult {
        if let issue = helperInstallationIssue(action) { return .rejected(issue) }
        dismissHelperChangeError()
        return beginHelperInstallation(action)
    }

    @discardableResult
    private func beginHelperInstallation(_ action: HelperInstallationAction, beforeAuthorization: () -> Void = {},
                                         onFailure: ((String) -> Void)? = nil) -> SessionOperationResult {
        beforeAuthorization()
        return helper.requestInstallation(remove: action == .remove, onFailure: onFailure)
    }

    private let defaults: UserDefaults
    private let operations: SessionOperations
    private let resources: SessionPowerResources
    private var cancelTicks: (() -> Void)?
    private var cancelThermalChecks: (() -> Void)?
    private var files: SessionFiles?
    private var configuration: SessionConfiguration?
    private var monitor: SessionMonitor?
    private var control = SessionControl()
    private var authorization: SessionAuthorization?
    private var helperRequestID: UUID?
    private var recoveryStartedAt: TimeInterval?
    private var statusReadFailedAt: TimeInterval?
    private var authorizationFinishedAt: TimeInterval?
    private var pendingError: SessionMessage?
    private static let displayChangeInterrupted: SessionMessage = "Wakecup stopped before the display setting could change."
    private static let thermalChangeInterrupted: SessionMessage = "Wakecup stopped before the thermal cutoff could change."
    private static let thermalStopNotice = SessionMessage(SessionTermination.thermal.text, cause: .thermalStop)
    private static let restartExpired: SessionMessage = "The Wakecup timer ended. “Keep awake with lid closed” was not changed."
    private var recovering: Bool { recoveryStartedAt != nil }
    var recoveryInProgress: Bool { recovering && busy }
    private var lastStatus: SessionStatus?
    private struct PendingSettings {
        let update: SessionLiveUpdate
        let sentAt: TimeInterval
        let duration: EndTimeSelection.Choice?
        let display: DisplayMode?
        let thermal: ThermalChange?
    }
    private struct RestartRequest {
        let closedLid: Bool
        let deadline: TimeInterval?
        var power: SessionPowerSettings? = nil
        var duration: EndTimeSelection.Choice? = nil
        var display: DisplayMode? = nil
        var thermal: ThermalChange? = nil
        var appliesPanelDraft = false
    }
    private struct StartSettings {
        let closedLid: Bool
        let power: SessionPowerSettings
        let endTime: EndTimeSelection.Choice?
        let display: DisplayMode
    }
    private var pendingStart: StartSettings?
    @Published private(set) var settingsResult: SessionOperationResult? {
        didSet { stopNotice?.includesSettingsResult = false }
    }
    private var pendingSettings: PendingSettings?
    private var interruptedSettingsAtStop: SessionMessage?
    private var thermalSelectionRequest: UUID?
    private var nextSettingsRevision: UInt64 = 0
    @Published private var restartRequest: RestartRequest?
    private var guardianExitWaitSince: TimeInterval?
    var statusDidChange: (() -> Void)?
    var onReminderEvent: ((SessionReminder.Event) -> Void)?
    var showRequested: (() -> Void)?
    var quitRequested: (() -> Void)?

    static let returningControlMessage: SessionMessage = "Returning control to macOS…"

    private var hasRunningSession: Bool { phase.isBusy || isRestarting }
    var isReturningControl: Bool {
        !recovering && !isRestarting && (phase == .stopping || display.isReturningControl)
    }
    var needsBrightnessRecovery: Bool { !hasRunningSession && isBacklightOff && !display.transitioning }
    // The guardian can finish before the display worker releases the last system resources.
    var statusPhase: AppSessionPhase {
        if isReturningControl { return .stopping }
        if needsBrightnessRecovery { return .failed }
        return phase
    }
    var busy: Bool { hasRunningSession || display.isReturningControl }
    @Published private(set) var installingUpdate = false
    var updateInstallationBlock: UpdateInstallationBlock? {
        if busy || display.transitioning { return .session }
        if needsRecovery || needsBrightnessRecovery { return .recovery }
        if helper.working { return .helper }
        return nil
    }

    func beginUpdateInstallation() -> Bool {
        guard !installingUpdate, updateInstallationBlock == nil else { return false }
        installingUpdate = true
        return true
    }

    func endUpdateInstallation() { installingUpdate = false }

    var startPowerRestriction: PowerRestriction? {
        guard !busy, !needsRecovery else { return nil }
        return powerRestriction(power, mode: allowBattery ? .battery : .ac, threshold: Int(threshold))
    }
    var startThermalRestricted: Bool {
        !busy && !needsRecovery && thermalStopLevel.reached(by: operations.readThermalState())
    }
    private var reminder = SessionReminder()

    private func updateReminder() {
        let target = phase == .active || isRestarting ? deadline : nil
        if let event = reminder.update(deadline: target, now: operations.now(), minutes: timerPreferences.reminderMinutes) {
            onReminderEvent?(event)
        }
    }

    private func publishTimerState() {
        updateReminder()
        statusDidChange?()
    }

    func completeReminderSubmission(_ id: UUID, accepted: Bool) -> Bool {
        guard let deadline, deadline > operations.now() else { return false }
        return reminder.complete(id, accepted: accepted)
    }

    func extendFromReminder(_ id: UUID) -> Bool {
        guard phase == .active, !isRestarting,
              reminder.accepts(id, deadline: deadline, now: operations.now()),
              let result = try? applySettings(endTime: presetChoice(.oneHour), closedLid: nil,
                  allowBattery: nil, threshold: nil, displayMode: nil, starting: false, source: .reminder) else { return false }
        switch result {
        case .completed, .pending: return true
        default: return false
        }
    }

    var remaining: Int? { deadline.map { max(0, Int(ceil($0 - now))) } }
    var endDate: Date? {
        deadline.map { operations.wallNow().addingTimeInterval($0 - operations.now()) }
    }

    var currentDate: Date { operations.wallNow() }
    var selectedEndDate: Date? {
        if phase == .active && !draft.time.dirty { return endDate }
        return draft.time.choice.date(from: currentDate)
    }

    var selectedEndTimePreset: EndTimeSelection.Preset? {
        guard !draft.time.invalid else { return nil }
        if phase == .active && !draft.time.dirty {
            return deadline == nil ? .indefinitely : nil
        }
        guard case .preset(let preset, _) = draft.time.choice else { return nil }
        return preset
    }

    var selectedEndCalendarDate: Date? { draft.time.unresolved?.day ?? selectedEndDate }
    var unresolvedEndClockTime: EndTimeSelection.ClockTime? { draft.time.unresolved?.clockTime }

    // Starting to type from infinity chooses today, even near midnight.
    var selectedEndDay: Date { selectedEndCalendarDate ?? currentDate }

    func selectEndDay(_ day: Date, calendar: Calendar) {
        guard canEditSettingsDraft else { return }
        if let currentDay = selectedEndCalendarDate, calendar.isDate(currentDay, inSameDayAs: day) { return }
        editEndClock(draft.time.editDay(day, selectedDate: selectedEndDate, now: currentDate, calendar: calendar))
    }

    func editEndClock(_ edit: EndTimeSelection.ClockEdit) {
        guard canEditSettingsDraft else { return }
        switch edit {
        case .resolved(let date):
            selectEndDate(date)
        case .nonexistent(let clock, let day):
            draft.time.unresolved = (day, clock)
            setEndTimeInputInvalid(true)
        case .incomplete:
            setEndTimeInputInvalid(true)
        case .empty:
            if phase == .active && deadline == nil {
                selectEndTime(.preset(.indefinitely, date: nil))
            } else {
                setEndTimeInputInvalid(selectedEndDate != nil || draft.time.unresolved != nil)
            }
        }
    }

    var presetsExtendTimer: Bool { phase == .active && deadline != nil }

    func selectEndTimePreset(_ minutes: Int) {
        guard let preset = EndTimeSelection.Preset(rawValue: minutes) else { return }
        selectEndTime(presetChoice(preset))
    }

    private func presetChoice(_ preset: EndTimeSelection.Preset) -> EndTimeSelection.Choice {
        let base = presetsExtendTimer ? endDate ?? currentDate : currentDate
        return .preset(preset, date: preset.duration.map { base.addingTimeInterval($0) })
    }

    func selectEndDate(_ date: Date) {
        guard date.timeIntervalSinceReferenceDate.isFinite else { return }
        if date == selectedEndDate && !draft.time.invalid && !draft.time.dirty { return }
        selectEndTime(.date(date))
    }

    private func selectEndTime(_ choice: EndTimeSelection.Choice) {
        guard canEditSettingsDraft else { return }
        defer { syncBacklightCountdown() }
        settingsMessage = nil
        draft.time.select(choice, active: phase == .active, endDate: endDate)
        if phase != .active { saveEndTimeChoice(choice) }
    }

    func setEndTimeInputInvalid(_ invalid: Bool) {
        guard canEditSettingsDraft else { return }
        let wasInvalid = draft.time.invalid
        draft.time.setInvalid(invalid, active: phase == .active, endDate: endDate)
        if draft.time.invalid != wasInvalid { settingsMessage = nil }
        syncBacklightCountdown()
    }

    init(defaults: UserDefaults = .standard, operations: SessionOperations? = nil,
         helper: PrivilegedHelperController? = nil) {
        self.defaults = defaults
        timerPreferences = TimerPreferences(defaults: defaults)
        options = SessionOptions(defaults: defaults)
        let helper = helper ?? PrivilegedHelperController(defaults: defaults)
        self.helper = helper
        let operations = operations ?? .system(helper: helper)
        self.operations = operations
        let resources = SessionPowerResources(startAssertions: operations.startAssertions, stopAssertions: operations.stopAssertions,
            readThermalState: operations.readThermalState, restoreAfterThermalStop: operations.restoreBacklightAfterThermalStop)
        self.resources = resources
        display = DisplayModeController(defaults: defaults, operations: .init(
            assertions: resources.holdAssertions,
            enter: { complete in operations.enterBacklight(resources.darkeningPermission(), complete) },
            restore: operations.restoreBacklight, validate: operations.validateDisplayShortcut,
            register: operations.registerDisplayShortcut, unregister: operations.unregisterDisplayShortcut,
            checkBacklight: operations.checkBacklight))
        now = operations.now()
        power = operations.readPower()
        restoreSavedEndTime()
        thermalStopLevel = defaults.string(forKey: "thermalStopLevel").flatMap(ThermalStopLevel.init(rawValue:)) ?? .critical
        showInMenuBar = defaults.object(forKey: "showInMenuBar") as? Bool ?? true
        helperObservation = helperStatuses.dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
        displayObservation = display.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        displayErrorObservation = display.$error.sink { [weak self] error in
            guard let self else { return }
            self.displayNotice = self.operationNotice(error)
        }
        refreshLoginState()
        display.shortcutPressed = { [weak self] in self?.handleDisplayShortcut() }
        timerPreferences.reminderDidChange = { [weak self] in self?.updateReminder() }
        inspectPreviousSession()
        cancelTicks = operations.scheduleTicks { [weak self] in self?.tick() }
        cancelThermalChecks = operations.scheduleThermalChecks { [weak resources] in resources?.checkTemperature() }
    }

    deinit {
        cancelThermalChecks?()
        cancelTicks?()
    }

    private static let thermalStopWarningDismissedKey = "thermalStopWarningDismissed"

    var requiresThermalStopConfirmation: Bool {
        !defaults.bool(forKey: Self.thermalStopWarningDismissedKey)
    }

    func selectThermalStopLevel(_ level: ThermalStopLevel,
                                confirm: (@escaping (ThermalStopConfirmation?) -> Void) -> Void) {
        guard canEditSettingsDraft, level != selectedThermalStopLevel else { return }
        thermalSelectionRequest = nil
        if level == .disabled, thermalStopLevel != .disabled, requiresThermalStopConfirmation {
            let request = UUID()
            thermalSelectionRequest = request
            let selection = selectedThermalStopLevel
            let currentSession = configuration?.id
            let currentPhase = phase
            confirm { [weak self] confirmation in
                guard let self, self.thermalSelectionRequest == request else { return }
                self.thermalSelectionRequest = nil
                guard let confirmation else { return }
                self.rememberThermalConsent(confirmation)
                guard self.canEditSettingsDraft, self.phase == currentPhase, self.configuration?.id == currentSession,
                      self.selectedThermalStopLevel == selection else { return }
                self.editThermalStopLevel(level, confirmation: confirmation)
            }
        } else {
            editThermalStopLevel(level, confirmation: nil)
        }
    }

    private func editThermalStopLevel(_ level: ThermalStopLevel, confirmation: ThermalStopConfirmation?) {
        if phase == .active {
            settingsMessage = nil
            draft.thermal = level == thermalStopLevel ? nil : ThermalChange(level: level, confirmation: confirmation)
            syncBacklightCountdown()
        } else {
            setThermalStopLevel(level, confirmation: confirmation)
        }
    }

    private func rememberThermalConsent(_ confirmation: ThermalStopConfirmation?) {
        guard confirmation == .remember, requiresThermalStopConfirmation else { return }
        defaults.set(true, forKey: Self.thermalStopWarningDismissedKey)
    }

    @discardableResult
    func setThermalStopLevel(_ level: ThermalStopLevel,
                             confirmation: ThermalStopConfirmation? = nil) -> SessionOperationResult {
        if level == .disabled { rememberThermalConsent(confirmation) }
        guard canEditSettingsDraft else {
            return .rejected("Wakecup is busy. Check its status and try again.")
        }
        if phase == .active, let deadline, operations.now() >= deadline {
            tick()
            return .rejected(Self.thermalChangeInterrupted)
        }
        let result = commitThermalStopLevel(level, confirmation: confirmation)
        if case .confirmationRequired = result { return result }
        settingsResult = result
        if case .rejected(let issue) = result, issue.cause == .thermalChangeFailed {
            // An immediate command has no panel Apply to cancel the backlight countdown.
            settingsNotice = operationNotice(issue)
            objectWillChange.send()
        } else if settingsNotice?.message.cause == .thermalChangeFailed {
            if settingsMessage?.cause == .thermalChangeFailed {
                settingsMessage = nil
            } else {
                settingsNotice = nil
                objectWillChange.send()
            }
        }
        return result
    }

    private static let thermalChangeFailure = SessionMessage("Could not change the thermal cutoff.", cause: .thermalChangeFailed)

    private func commitThermalStopLevel(_ level: ThermalStopLevel,
                                        confirmation: ThermalStopConfirmation?) -> SessionOperationResult {
        guard level != thermalStopLevel else { return .completed }
        if level == .disabled && requiresThermalStopConfirmation && confirmation == nil {
            return .confirmationRequired
        }
        do {
            if phase == .active { try resources.setThermalLevel(level) }
            thermalSelectionRequest = nil
            thermalStopLevel = level
            defaults.set(level.rawValue, forKey: "thermalStopLevel")
            if draft.thermal?.level == level { draft.thermal = nil }
            return .completed
        } catch is SessionTermination {
            return .rejected(Self.thermalStopNotice)
        } catch {
            return .rejected(Self.thermalChangeFailure)
        }
    }

    var endTimeIssue: EndTimeSelection.Issue? { draft.time.issue(active: phase == .active, now: currentDate) }
    var durationInputIsValid: Bool { endTimeIssue == nil }
    func selectedDuration() throws -> TimeInterval? { try draft.time.duration(from: currentDate) }

    private func saveEndTimeChoice(_ choice: EndTimeSelection.Choice) {
        EndTimeDraft.save(choice, to: defaults, now: currentDate)
    }

    private func restoreSavedEndTime() {
        draft.time = EndTimeDraft.saved(in: defaults, now: currentDate)
    }

    private func commitOptions(closedLid: Bool, power: SessionPowerSettings) {
        guard closedLid != self.closedLid || power != options.power else {
            options.save(to: defaults)
            return
        }
        var updated = options
        updated.closedLid = closedLid
        updated.power = power
        options = updated
    }

    func editClosedLid(_ enabled: Bool) {
        guard canChangeClosedLid, enabled != selectedClosedLid else { return }
        defer { syncBacklightCountdown() }
        settingsMessage = nil
        if phase == .active {
            draft.closedLid = enabled == closedLid ? nil : enabled
            draft.lidIsClosed = draft.closedLid == nil ? nil : operations.readLidClosed()
        } else { options.closedLid = enabled }
    }

    func editAllowBattery(_ enabled: Bool) {
        guard canEditSettingsDraft, enabled != selectedAllowBattery else { return }
        defer { syncBacklightCountdown() }
        settingsMessage = nil
        guard phase == .active else { options.power.allowBattery = enabled; return }
        draft.changePower(currentPowerSettings) { $0.allowBattery = enabled }
    }

    func editThreshold(_ threshold: Double) {
        guard canEditSettingsDraft else { return }
        defer { syncBacklightCountdown() }
        guard Self.validThreshold(threshold) else {
            settingsMessage = "Choose a battery stop threshold between 10% and 90%."
            return
        }
        settingsMessage = nil
        guard threshold != selectedThreshold else { return }
        guard phase == .active else { options.power.threshold = threshold; return }
        draft.changePower(currentPowerSettings) { $0.threshold = threshold }
    }

    private static func validThreshold(_ value: Double) -> Bool {
        value.isFinite && value.rounded() == value
            && (Double(BatteryThreshold.range.lowerBound)...Double(BatteryThreshold.range.upperBound)).contains(value)
    }

    func discardSettingsDraft() {
        guard !settingsApplying, !isRestarting else { return }
        thermalSelectionRequest = nil
        // Before Start the choice is the selected endpoint, not an unapplied edit.
        draft = SessionSettingsDraft(time: EndTimeDraft(choice: draft.time.choice))
        settingsMessage = nil
        syncBacklightCountdown()
    }

    func applySettingsDraft() {
        // The button uses the last sample. A lid-mode change checks current lid and power state.
        guard canSubmitSettingsDraft else { return }
        if draft.thermal != nil, let deadline, operations.now() >= deadline {
            tick()
            return
        }
        defer { syncBacklightCountdown() }
        settingsMessage = nil
        let proposedDisplay = draft.display
        let duration = draft.time.dirty ? draft.time.choice : nil
        let targetDeadline: TimeInterval?
        if duration != nil {
            do { targetDeadline = try selectedDuration().map { operations.now() + $0 } }
            catch { settingsMessage = SessionMessage(reason: error.localizedDescription); return }
        } else {
            targetDeadline = deadline
        }
        _ = applySessionChanges(closedLid: draft.closedLid, power: draft.power, deadline: targetDeadline,
                            duration: duration, display: proposedDisplay, thermal: draft.thermal, source: .panel)
    }

    private func applySessionChanges(closedLid: Bool?, power: SessionPowerSettings?, deadline targetDeadline: TimeInterval?,
                                     duration: EndTimeSelection.Choice?, display: DisplayMode?,
                                     thermal: ThermalChange? = nil, source: SettingsSource) -> SessionOperationResult {
        let appliesPanelDraft = source == .panel
        if let closedLid {
            let targetPower = power ?? currentPowerSettings
            // A restart must be able to start under the proposed power policy.
            let latestPower = operations.readPower()
            if let restriction = powerRestriction(latestPower, mode: targetPower.mode, threshold: Int(targetPower.threshold)) {
                self.power = latestPower
                return rejectSettings(SessionMessage(reason: restriction.reason), showsResult: !appliesPanelDraft)
            }
            return restartClosedLid(RestartRequest(closedLid: closedLid, deadline: targetDeadline, power: power,
                duration: duration, display: display, thermal: thermal, appliesPanelDraft: appliesPanelDraft))
        } else if power != nil || duration != nil {
            return submitSettings(power: power ?? currentPowerSettings, deadline: targetDeadline, duration: duration,
                                  display: display, thermal: thermal, source: source)
        }
        if thermal != nil || display != nil {
            return applyAdditionalSettings(thermal: thermal, display: display, appliesPanelDraft: appliesPanelDraft)
        }
        settingsResult = .completed
        return .completed
    }

    @discardableResult
    func applySettings(endTime: EndTimeSelection.Choice?, closedLid: Bool?, allowBattery: Bool?,
                       threshold: Int?, displayMode: DisplayMode?, starting: Bool,
                       source: SettingsSource = .automation) throws -> SessionOperationResult {
        if needsRecovery { return .rejected(Self.recoveryRequired) }
        guard canEditSettingsDraft, !display.transitioning, !starting || !busy else {
            throw WakecupError(message: "Wakecup is busy. Check its status and try again.")
        }
        let power = SessionPowerSettings(allowBattery: allowBattery ?? self.allowBattery,
                              threshold: threshold.map(Double.init) ?? self.threshold)
        guard Self.validThreshold(power.threshold) else { throw WakecupError(message: "Battery threshold must be 10–90%.") }
        let targetMode = displayMode ?? self.displayMode
        if targetMode == .backlightOff && displayShortcut == nil {
            throw WakecupError(message: "Configure a restore brightness shortcut first.")
        }
        let nextLid = closedLid ?? self.closedLid
        if starting {
            return try start(with: StartSettings(closedLid: nextLid, power: power, endTime: endTime, display: targetMode))
        }
        let duration = try endTime?.validatedDuration(from: currentDate)
        settingsMessage = nil
        display.clearError()
        if phase == .active {
            let targetDeadline = endTime == nil ? deadline : duration.map { operations.now() + $0 }
            return applySessionChanges(closedLid: nextLid == self.closedLid ? nil : nextLid,
                power: power == currentPowerSettings ? nil : power,
                deadline: targetDeadline, duration: endTime,
                display: targetMode == self.displayMode ? nil : targetMode, source: source)
        } else {
            let previousEndTime = draft.time.choice
            let changedLidOrPower = nextLid != self.closedLid || power != currentPowerSettings
            if let endTime {
                selectEndTime(endTime)
                endTimeReplacementID = UUID()
            }
            commitOptions(closedLid: nextLid, power: power)
            if targetMode != self.displayMode {
                let changed = changedLidOrPower || draft.time.choice != previousEndTime
                return applySettingsDisplay(targetMode, afterOtherChanges: changed, appliesPanelDraft: false)
            }
            settingsResult = .completed
            return .completed
        }
    }

    private static let settingsFailure: SessionMessage = "Could not apply settings. The current settings remain active."

    @discardableResult
    private func rejectSettings(_ issue: SessionMessage, showsResult: Bool = true) -> SessionOperationResult {
        settingsMessage = issue
        if !showsResult { settingsNotice = nil }
        let result = SessionOperationResult.rejected(issue)
        settingsResult = result
        return result
    }

    private func submitSettings(power: SessionPowerSettings, deadline targetDeadline: TimeInterval?,
                                duration: EndTimeSelection.Choice?, display: DisplayMode?, thermal: ThermalChange?,
                                source: SettingsSource) -> SessionOperationResult {
        guard phase == .active, pendingSettings == nil, let config = configuration,
              nextSettingsRevision < UInt64.max else { return rejectSettings(Self.settingsFailure) }
        let time = operations.now()
        guard deadline.map({ time < $0 }) ?? true else {
            tick()
            return rejectSettings(Self.settingsFailure)
        }
        let revision = nextSettingsRevision + 1
        let update = SessionLiveUpdate(revision: revision, powerMode: power.mode, threshold: Int(power.threshold), deadline: targetDeadline)
        var candidate = control
        candidate.update = update
        do {
            if config.closedLid {
                guard let files else { return rejectSettings(Self.settingsFailure) }
                try resources.updateGuardianSettings(update, files: files)
            }
            control = candidate
            nextSettingsRevision = revision
            pendingSettings = PendingSettings(update: update, sentAt: time, duration: duration,
                                              display: display, thermal: thermal)
            liveSettingsSource = source
            settingsResult = .pending()
            if !config.closedLid { tick() }
            return settingsResult ?? rejectSettings(Self.settingsFailure)
        } catch {
            return rejectSettings(Self.settingsFailure)
        }
    }

    private func reconcileSettings(_ status: SessionStatus) {
        guard let revision = status.settingsRevision, let mode = status.powerMode, let threshold = status.threshold,
              let pending = pendingSettings, revision >= pending.update.revision, let source = liveSettingsSource else { return }
        pendingSettings = nil
        liveSettingsSource = nil
        let previousPower = currentPowerSettings
        commitOptions(closedLid: closedLid, power: .init(allowBattery: mode == .battery, threshold: Double(threshold)))
        if let error = status.settingsError {
            rejectSettings(SessionMessage(reason: error))
            if source == .reminder { showRequested?() }
        } else {
            settingsResult = .completed
            settingsMessage = nil
            draft.reconcilePower(previous: previousPower, current: currentPowerSettings, applied: source == .panel)
            if let choice = pending.duration {
                saveEndTimeChoice(choice)
                draft.time.reconcile(choice, endDate: endDate, appliesDraft: source == .panel)
            }
            if phase == .active, status.phase == .active {
                _ = applyAdditionalSettings(thermal: pending.thermal, display: pending.display, afterOtherChanges: true,
                                            appliesPanelDraft: source == .panel)
            } else if pending.thermal != nil || pending.display != nil {
                let issue: SessionMessage = pending.thermal == nil ? Self.displayChangeInterrupted
                    : Self.thermalChangeInterrupted
                interruptedSettingsAtStop = issue
                settingsResult = .partiallyApplied(issue)
            }
        }
    }

    private func restartClosedLid(_ request: RestartRequest) -> SessionOperationResult {
        guard canChangeClosedLid else { return rejectSettings(Self.settingsFailure) }
        let lidClosed = operations.readLidClosed()
        draft.lidIsClosed = lidClosed
        guard lidClosed == false else {
            return rejectSettings("Open the lid before changing closed-lid mode.", showsResult: !request.appliesPanelDraft)
        }
        if request.closedLid {
            guard !(helper.selected && helper.checking) else {
                return rejectSettings("Wait for the check to finish.")
            }
            do {
                guard try !operations.readSleepDisabled() else {
                    return rejectSettings("Sleep is already disabled by a system setting. Wakecup will not change an existing setting.")
                }
            } catch { return rejectSettings(SessionMessage(reason: error.localizedDescription)) }
        }
        guard deadline.map({ operations.now() < $0 }) ?? true else {
            tick()
            return rejectSettings(Self.restartExpired)
        }
        settingsResult = .pending()
        restartRequest = request
        guardianExitWaitSince = nil
        requestStop()
        let result = settingsResult ?? rejectSettings(Self.settingsFailure)
        if case .pending = result, waitingForPassword {
            return .pending("Confirm the macOS authorization prompt if it appears.")
        }
        return result
    }

    private func becameActive() {
        let start = pendingStart
        pendingStart = nil
        let restart = restartRequest
        let wasRestarting = isRestarting
        cancelRestart()
        settingsMessage = nil
        let previousPower = currentPowerSettings
        commitOptions(closedLid: start?.closedLid ?? restart?.closedLid ?? closedLid,
                      power: start?.power ?? restart?.power ?? previousPower)
        if let choice = start?.endTime ?? restart?.duration {
            saveEndTimeChoice(choice)
            draft.time.reconcile(choice, endDate: endDate, appliesDraft: start != nil || restart?.appliesPanelDraft == true)
        }
        if draft.closedLid == closedLid || restart?.appliesPanelDraft == true { draft.closedLid = nil }
        draft.reconcilePower(previous: previousPower, current: currentPowerSettings, applied: restart?.appliesPanelDraft == true)
        if let start, start.display != displayMode {
            display.setMode(start.display, running: true, now: operations.now(), assertionsAlreadyApplied: true)
        } else if let restart, restart.thermal != nil || restart.display != nil {
            _ = applyAdditionalSettings(thermal: restart.thermal, display: restart.display, afterOtherChanges: true,
                                        appliesPanelDraft: restart.appliesPanelDraft)
            if restart.display == nil { display.activateIfConfigured(at: operations.now()) }
        } else {
            if wasRestarting { settingsResult = .completed }
            display.activateIfConfigured(at: operations.now())
        }
        if !wasRestarting {
            settingsResult = nil
            draft.time.clearError()
            draft.time.dirty = false
        }
    }

    private func applyAdditionalSettings(thermal: ThermalChange?, display: DisplayMode?,
                                         afterOtherChanges: Bool = false, appliesPanelDraft: Bool) -> SessionOperationResult {
        var changed = afterOtherChanges
        if let thermal {
            let previous = thermalStopLevel
            let result = commitThermalStopLevel(thermal.level, confirmation: thermal.confirmation)
            switch result {
            case .completed:
                changed = changed || thermalStopLevel != previous
            case .rejected(let issue):
                if !changed { return rejectSettings(issue) }
                settingsMessage = issue
                settingsResult = .partiallyApplied(issue)
                return .partiallyApplied(issue)
            default:
                return result
            }
        }
        if let display {
            return applySettingsDisplay(display, afterOtherChanges: changed, appliesPanelDraft: appliesPanelDraft)
        }
        settingsResult = .completed
        return .completed
    }

    private func applySettingsDisplay(_ mode: DisplayMode, afterOtherChanges: Bool,
                                      appliesPanelDraft: Bool) -> SessionOperationResult {
        let startedDuringSession = hasRunningSession
        let result = setDisplayMode(mode) { [weak self] result in
            // Synchronous completions are handled through the return value below.
            guard let self, self.displaySettingsApplying else { return }
            self.displaySettingsApplying = false
            self.finishDisplaySettings(result, mode: mode, afterOtherChanges: afterOtherChanges,
                                       startedDuringSession: startedDuringSession, appliesPanelDraft: appliesPanelDraft)
            self.statusDidChange?()
        }
        if case .pending = result {
            displaySettingsApplying = true
            settingsResult = result
            return result
        }
        return finishDisplaySettings(result, mode: mode, afterOtherChanges: afterOtherChanges,
                                     startedDuringSession: startedDuringSession, appliesPanelDraft: appliesPanelDraft)
    }

    @discardableResult
    private func finishDisplaySettings(_ result: SessionOperationResult, mode: DisplayMode, afterOtherChanges: Bool,
                                       startedDuringSession: Bool, appliesPanelDraft: Bool) -> SessionOperationResult {
        let outcome: SessionOperationResult
        if case .completed = result, displayMode != mode {
            outcome = .rejected(Self.displayChangeInterrupted)
        } else {
            outcome = result
        }

        let recorded: SessionOperationResult
        switch outcome {
        case .completed:
            if draft.display == displayMode { discardDisplayModeDraft() }
            recorded = outcome
        case .rejected(let issue):
            if afterOtherChanges, startedDuringSession, !hasRunningSession, let reason = message {
                let partial = SessionOperationResult.partiallyApplied(issue)
                settingsResult = partial
                setSessionNotice(reason, includesSettingsResult: true)
                return partial
            }
            if appliesPanelDraft {
                settingsMessage = issue
                syncBacklightCountdown()
            } else if afterOtherChanges {
                settingsNotice = operationNotice(issue)
                objectWillChange.send()
            }
            recorded = afterOtherChanges ? .partiallyApplied(issue) : outcome
        default:
            recorded = outcome
        }
        settingsResult = recorded
        return recorded
    }

    @discardableResult
    private func setDisplayMode(_ mode: DisplayMode, completion: ((SessionOperationResult) -> Void)? = nil) -> SessionOperationResult {
        guard canChangeDisplayMode else { return .rejected(Self.settingsFailure) }
        let result = display.setMode(mode, running: phase == .active, now: operations.now(), completion: completion)
        statusDidChange?()
        return result
    }

    func selectDisplayMode(_ mode: DisplayMode, configureShortcut: ((@escaping (Bool) -> Void) -> Void)? = nil) {
        guard canChangeDisplayMode else { return }
        pendingDisplayModeSelection = nil
        guard mode != (draft.display ?? displayMode) else { return }
        settingsMessage = nil
        if mode == .backlightOff && displayShortcut == nil {
            guard let configureShortcut else { setDisplayMode(mode); return }
            let request = UUID()
            pendingDisplayModeSelection = request
            configureShortcut { [weak self] saved in
                guard let self, self.pendingDisplayModeSelection == request else { return }
                self.pendingDisplayModeSelection = nil
                if saved, self.displayShortcut != nil { self.selectDisplayMode(mode) }
            }
            return
        }
        guard phase == .active else { setDisplayMode(mode); return }
        if mode == displayMode { discardDisplayModeDraft(); return }
        draft.display = mode
        syncBacklightCountdown()
    }

    private func discardDisplayModeDraft() {
        guard draft.display != nil else { return }
        draft.display = nil
        syncBacklightCountdown()
    }

    @discardableResult
    func cancelBacklightCountdown() -> SessionOperationResult {
        guard display.hasCountdown else { return .completed }
        let result = display.cancelBlackout()
        if draft.display == displayMode { discardDisplayModeDraft() }
        statusDidChange?()
        return result
    }

    func beginDisplayShortcutEditing() {
        editingDisplayShortcut = true
        syncBacklightCountdown()
    }

    func endDisplayShortcutEditing() {
        editingDisplayShortcut = false
        syncBacklightCountdown()
    }

    private func syncBacklightCountdown() {
        guard phase == .active, !isRestarting, display.hasCountdown else { return }
        if settingsMessage != nil {
            // A failed Apply must not leave an already armed blackout behind.
            display.cancelBlackout()
            if draft.display == displayMode { draft.display = nil }
        } else if editingDisplayShortcut || hasSettingsDraft || settingsApplying {
            display.pauseCountdown()
        } else {
            display.resumeCountdown(at: operations.now())
        }
    }

    func displayShortcutConflict(for shortcut: DisplayShortcut) -> DisplayShortcutConflict? {
        operations.checkDisplayShortcutConflict(shortcut)
    }

    @discardableResult
    func setDisplayShortcut(_ shortcut: DisplayShortcut?, reviewedConflict: DisplayShortcutConflict? = nil) throws -> SessionOperationResult {
        guard canChangeDisplayShortcut else { throw WakecupError(message: "display.shortcut.locked") }
        if let shortcut {
            guard shortcut.isValid else { throw DisplayHotKeyError.invalid }
            let conflict = displayShortcutConflict(for: shortcut)
            guard conflict != .system, conflict == reviewedConflict else { throw DisplayShortcutReviewRequired(conflict: conflict) }
        }
        let result = try display.setShortcut(shortcut, running: phase == .active)
        if shortcut == nil, draft.display == .backlightOff { discardDisplayModeDraft() }
        return result
    }

    @discardableResult
    func restoreBrightness() -> SessionOperationResult {
        let result = display.restoreForUser(running: phase == .active && !isRestarting)
        statusDidChange?()
        return result
    }

    private func handleDisplayShortcut() {
        let running = phase == .active && !isRestarting
        if display.isBacklightOff || display.transitioning {
            // The same chord is still an escape if an earlier restoration failed.
            restoreBrightness()
            return
        } else if running, canChangeDisplayMode, !editingDisplayShortcut, statusReadFailedAt == nil,
                  deadline.map({ operations.now() < $0 }) ?? true {
            display.darkenImmediately()
            if draft.display == displayMode { discardDisplayModeDraft() }
        } else { return }
        statusDidChange?()
    }

    func start() { _ = try? start(with: nil) }

    private func start(with candidate: StartSettings?) throws -> SessionOperationResult {
        guard !installingUpdate, !busy, !needsRecovery, !helper.working, !display.transitioning else {
            throw WakecupError(message: "Wakecup is busy. Check its status and try again.")
        }
        if (candidate?.closedLid ?? closedLid) && helper.selected && helper.checking {
            throw WakecupError(message: "Wait for the helper check to finish.")
        }
        // A previous failed brightness recovery keeps its escape action armed.
        // Resolve it before starting another timer or restoration child.
        if isBacklightOff {
            display.finish()
            guard !isBacklightOff else { throw WakecupError(message: "Restore brightness before starting Wakecup.") }
        }
        // Refresh here as well as on ticks: power can change just before a click.
        power = operations.readPower()
        let targetPower = candidate?.power ?? currentPowerSettings
        if let restriction = powerRestriction(power, mode: targetPower.mode, threshold: Int(targetPower.threshold)) {
            throw WakecupError(message: SessionMessage(reason: restriction.reason).text(using: { $0 }))
        }
        message = nil
        beginStart(restart: nil, candidate: candidate)
        switch phase {
        case .active: return .completed
        case .authorizing, .stopping:
            return .pending(waitingForPassword ? "Confirm the macOS authorization prompt if it appears." : nil)
        default: return .rejected(message ?? "Wakecup could not start. Check the current status.")
        }
    }

    private func beginStart(restart: RestartRequest?, candidate: StartSettings? = nil) {
        settingsMessage = nil
        let continuing = restart != nil
        do {
            try resources.checkStart(level: thermalStopLevel, continuing: continuing)
            let duration: TimeInterval?
            if let restart { duration = restart.deadline.map { max(1, $0 - operations.now()) } }
            else if let choice = candidate?.endTime {
                duration = try choice.validatedDuration(from: currentDate)
            } else { duration = try selectedDuration() }
            let choice = candidate?.endTime ?? draft.time.choice
            let absoluteDeadline: TimeInterval?
            if let restart { absoluteDeadline = restart.deadline }
            else { absoluteDeadline = choice.hasFixedDate ? duration.map { operations.now() + $0 } : nil }
            let targetPower = candidate?.power ?? restart?.power ?? currentPowerSettings
            let targetClosedLid = candidate?.closedLid ?? restart?.closedLid ?? closedLid
            let config = SessionConfiguration(id: UUID().uuidString, parentPID: getpid(), duration: duration,
                powerMode: targetPower.mode, threshold: Int(targetPower.threshold),
                closedLid: targetClosedLid, keepDisplayOn: candidate?.display.keepsDisplayOn ?? keepDisplayOn,
                parentIdentity: processIdentity(getpid()), absoluteDeadline: absoluteDeadline,
                thermalStopLevel: thermalStopLevel)
            _ = try SessionMonitor(configuration: config, now: operations.now())
            if config.closedLid, try operations.readSleepDisabled() {
                throw WakecupError(message: "Sleep is already disabled by a system setting. Wakecup will not change an existing setting.")
            }
            let newFiles = try config.closedLid ? operations.createFiles(config) : nil
            do {
                try resources.begin(id: config.id, level: thermalStopLevel, files: newFiles, continuing: continuing) { [weak self] id in
                    self?.thermalStopDetected(in: id)
                }
            } catch {
                if let newFiles { _ = resources.discardUnstarted(newFiles) }
                throw error
            }
            pendingStart = candidate
            configuration = config
            files = newFiles
            monitor = nil
            control = SessionControl()
            lastStatus = nil
            statusReadFailedAt = nil
            pendingError = nil
            pendingSettings = nil
            interruptedSettingsAtStop = nil
            liveSettingsSource = nil
            nextSettingsRevision = 0
            display.clearError()
            message = nil
            if restart == nil { deadline = nil }
            if let newFiles {
                defaults.set(newFiles.url.path, forKey: "lastSession")
                phase = .authorizing
                authorizationFinishedAt = nil
                usingInstalledHelper = operations.usesInstalledHelper()
                if usingInstalledHelper { runInstalledHelper(files: newFiles, restoreOnly: false) }
                else {
                    let task = operations.authorization(newFiles, false)
                    authorization = task
                    runAuthorization(task)
                }
            } else {
                try resources.holdAssertions(display: config.keepDisplayOn)
                let start = operations.now()
                monitor = try SessionMonitor(configuration: config, now: start)
                deadline = monitor?.deadline
                phase = .active
                becameActive()
            }
            tick()
        } catch let termination as SessionTermination where termination.code == .thermal {
            if continuing {
                prepareForThermalStop()
                fail(Self.thermalStopNotice)
            } else {
                fail("Wakecup cannot start because the Mac is too hot.")
            }
        } catch let issue as EndTimeSelection.Issue {
            fail(SessionMessage(issue.messageKey))
        } catch { fail(SessionMessage(reason: error.localizedDescription)) }
    }

    private func runInstalledHelper(files: SessionFiles, restoreOnly: Bool) {
        let requestID = UUID()
        helperRequestID = requestID
        let sessionID = configuration?.id
        operations.startHelper(files, restoreOnly) { [weak self] result in
            guard let self, self.configuration?.id == sessionID, self.helperRequestID == requestID, self.busy else { return }
            self.helperRequestID = nil
            self.authorizationFinishedAt = operations.now()
            if case .failure(let error) = result {
                // The reply can be lost after the guard has started. Always send
                // stop through the session files; never replay the root request.
                let helperError = SessionMessage("Helper request failed: %@", arguments: [error.localizedDescription])
                if restoreOnly {
                    self.pendingError = helperError
                    self.recoveryStartedAt = nil
                    self.fail(helperError)
                } else {
                    if self.pendingError == nil { self.pendingError = helperError }
                    self.requestStop()
                }
                self.showRequested?()
            }
            self.tick()
        }
    }

    private func runAuthorization(_ task: SessionAuthorization) {
        helperRequestID = nil
        let sessionID = configuration?.id
        do {
            try task.run { [weak self] result in
                guard let self else { return }
                guard self.configuration?.id == sessionID, self.authorization === task else { return }
                self.authorization = nil
                self.authorizationFinishedAt = self.operations.now()
                if self.recovering {
                    self.recoveryStartedAt = nil
                    if result.status == 0, let files = self.files,
                       let status = try? self.operations.readGuardianStatus(files), status.phase.isTerminal, status.sleepRestored {
                        self.finish(status)
                    } else { self.fail(Self.recoveryFailure) }
                } else if result.status != 0 {
                    // AppleScript appends its error number to the final line.
                    let cancelled = result.text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("(-128)")
                    if self.pendingError == nil {
                        self.pendingError = cancelled ? "Request cancelled. The session was not started." : "Could not authorize closed-lid mode."
                    }
                    if cancelled, self.discardUnstartedFiles() {
                        self.finishCancelledStartup()
                    } else {
                        self.requestStop()
                    }
                    self.showRequested?()
                }
                self.tick()
            }
        } catch {
            authorization = nil
            // A thrown launch error occurs before the authorization process runs.
            if !recovering { _ = discardUnstartedFiles() }
            recoveryStartedAt = nil
            fail(SessionMessage(reason: error.localizedDescription))
        }
    }

    func tick() {
        if draft.closedLid != nil { draft.lidIsClosed = operations.readLidClosed() }
        now = operations.now()
        power = operations.readPower()
        display.checkBacklight()
        defer {
            syncBacklightCountdown()
            if phase == .active, !isRestarting, statusReadFailedAt == nil, deadline.map({ now < $0 }) ?? true {
                display.advanceCountdown(at: now)
            }
            publishTimerState()
        }
        if let id = configuration?.id, resources.hasThermalStop(for: id) {
            thermalStopDetected(in: id)
        }
        if let restart = restartRequest, let reason = restartStopReason(restart) {
            pendingError = reason
            cancelRestart()
            requestStop()
            if phase == .stopping { finishDisplayAndReleaseAssertions() }
        }
        if needsRecovery, !busy { _ = refreshRecoveryStatus() }
        if let recoveryStartedAt, busy, let files, usingInstalledHelper || phase == .stopping {
            switch SessionRecoveryPlan.progress(files, using: operations, elapsed: now - recoveryStartedAt,
                                                 stopping: phase == .stopping) {
            case .waiting: break
            case .finished(let status):
                self.recoveryStartedAt = nil
                finish(status)
            case .timedOut:
                self.recoveryStartedAt = nil
                fail(Self.recoveryFailure)
            }
            return
        }
        guard hasRunningSession, !recovering, let config = configuration else { return }
        if config.closedLid {
            guard let files else { return }
            guard let status = try? operations.readGuardianStatus(files) else {
                let failedAt = statusReadFailedAt ?? now
                statusReadFailedAt = failedAt
                if now - failedAt >= 10 {
                    fail("Could not read guardian state.", requiresSleepConfirmation: true)
                }
                return
            }
            statusReadFailedAt = nil
            lastStatus = status
            if status.phase == .unknown {
                fail("Could not read guardian state.", requiresSleepConfirmation: true)
                return
            }
            if status.reasonCode == .thermal {
                resources.acceptThermalStop(for: config.id)
                thermalStopDetected(in: config.id)
            }
            if status.phase.expectsHeartbeat,
               !operations.guardianResponding(status, operations.now()) {
                fail("The guardian is not responding. Restore normal sleep to continue.")
                return
            }
            if let pending = pendingSettings, now - pending.sentAt > 8 {
                // Check the deadline before an acknowledgement can clear the pending request.
                pendingSettings = nil
                settingsMessage = liveSettingsSource == .reminder
                    ? "Wakecup could not confirm the extension and stopped the session."
                    : "Could not confirm the new settings."
                if status.phase == .active {
                    stop()
                    return
                }
            } else {
                // Only timely replies can update the timer. A display change may notify observers synchronously.
                if status.phase == .active, phase == .active || phase == .authorizing {
                    deadline = status.deadline
                }
                reconcileSettings(status)
            }
            switch status.phase {
            case .active:
                if phase == .authorizing {
                    do {
                        // A brightness restore can finish while authorization is pending.
                        try resources.holdAssertions(display: pendingStart?.display.keepsDisplayOn ?? keepDisplayOn)
                        phase = .active
                        becameActive()
                    }
                    catch {
                        if resources.hasThermalStop(for: config.id) { thermalStopDetected(in: config.id) }
                        else { pendingError = SessionMessage(reason: error.localizedDescription); requestStop() }
                        return
                    }
                }
            case .stopped, .failed: finish(status)
            case .restoring: phase = .stopping
            case .arming: break
            case .preparing:
                if authorization == nil, let finished = authorizationFinishedAt, now - finished > 5 {
                    resolveGuardianStartupTimeout(files)
                }
            case .unknown: break // Handled before applying settings or checking liveness.
            }
        } else if phase == .active, var monitor {
            let reason = monitor.step(now: now, control: control, power: power, ownerAlive: true)
            self.monitor = monitor
            deadline = monitor.deadline
            var status = SessionStatus(phase: reason == nil ? .active : .stopped)
            if let reason { status.setTermination(reason) }
            _ = status.update(from: monitor)
            reconcileSettings(status)
            if reason != nil { finish(status) }
        }
    }

    private func resolveGuardianStartupTimeout(_ files: SessionFiles) {
        let startupError: SessionMessage = "The guardian did not start. Sleep settings were not confirmed."
        do {
            if try confirmGuardianDidNotStart(files) {
                if phase == .stopping { finishCancelledStartup() }
                else { fail(startupError) }
            } else if let finished = authorizationFinishedAt, now - finished >= SessionStatus.responseTimeout {
                fail("Could not confirm that the guardian stopped.", requiresSleepConfirmation: true)
            } else if phase == .authorizing {
                pendingError = startupError
                phase = .stopping
            }
        } catch {
            fail("Could not send the stop request to the guardian.", requiresSleepConfirmation: true)
        }
    }

    private func sendGuardianStop(_ files: SessionFiles) throws {
        try resources.sendGuardianStop(files)
        control.stop = true
    }

    private func confirmGuardianDidNotStart(_ files: SessionFiles, checkSystemSleep: Bool = false) throws -> Bool {
        try sendGuardianStop(files)
        guard try files.tryLockGuardianAccess() else { return false }
        defer { files.unlockGuardianAccess() }
        // The guardian must read Stop under this same lock before changing sleep.
        if let status = try? operations.readGuardianStatus(files) {
            if status.phase == .preparing {
                _ = discardUnstartedFiles()
            } else {
                guard status.phase == .unknown, status.sleepRestored, checkSystemSleep,
                      (try? operations.readSleepDisabled()) == false else { return false }
                // A future record format can be left intact once the system
                // confirms there is no sleep change and no guardian can start.
                forgetSessionFiles(files)
            }
        } else {
            // On explicit retry, a missing status can be resolved by checking macOS.
            guard checkSystemSleep, (try? operations.readSleepDisabled()) == false else { return false }
            forgetSessionFiles(files)
        }
        return true
    }

    private func finishCancelledStartup() {
        var status = SessionStatus(phase: .stopped)
        status.setTermination(.startupCancelled)
        finish(status)
    }

    @discardableResult
    func stop() -> SessionOperationResult {
        if recoveryInProgress { return .pending(Self.recoveryProgress) }
        if !hasRunningSession && display.isReturningControl { return .pending(Self.returningControlMessage) }
        if needsRecovery { return .rejected(Self.recoveryRequired) }
        pendingStart = nil
        cancelRestart()
        let displayResult = display.finish()
        let stopResult = requestStop()
        switch stopResult {
        case .completed: return displayResult
        default: return stopResult
        }
    }

    private func thermalStopDetected(in id: String) {
        guard !recovering, hasRunningSession, configuration?.id == id,
              pendingError?.cause != .thermalStop else { return }
        prepareForThermalStop()
        if phase != .stopping { stop() }
    }

    private func prepareForThermalStop() {
        displaySettingsApplying = false
        pendingError = Self.thermalStopNotice
        pendingSettings = nil
        if case .pending = settingsResult { settingsResult = .rejected(Self.thermalStopNotice) }
        settingsMessage = nil
        cancelRestart()
    }

    private func restartStopReason(_ request: RestartRequest) -> SessionMessage? {
        if let limit = request.deadline, now >= limit { return Self.restartExpired }
        let policy = request.power ?? currentPowerSettings
        guard let restriction = powerRestriction(power, mode: policy.mode, threshold: Int(policy.threshold)) else { return nil }
        return SessionMessage("Session ended: %@.", arguments: [restriction.reason])
    }

    private func cancelRestart() {
        if restartRequest != nil { restartRequest = nil }
        guardianExitWaitSince = nil
    }

    @discardableResult
    private func requestStop() -> SessionOperationResult {
        if !isRestarting { draft.display = nil }
        display.cancelCountdown()
        guard hasRunningSession else { return .completed }
        defer { publishTimerState() }
        if let files, configuration?.closedLid == true {
            defer { authorization?.cancel() }
            do {
                try sendGuardianStop(files)
                phase = .stopping
                return .pending()
            } catch {
                let issue: SessionMessage = "Could not send the stop request to the guardian."
                fail(issue, requiresSleepConfirmation: true)
                return .rejected(issue)
            }
        }
        var status = SessionStatus(phase: .stopped)
        status.setTermination(.requested)
        finish(status)
        return .completed
    }

    private func finish(_ status: SessionStatus) {
        pendingStart = nil
        if let id = configuration?.id {
            if status.reasonCode == .thermal { resources.acceptThermalStop(for: id) }
            if status.reasonCode == .thermal || resources.hasThermalStop(for: id) {
                prepareForThermalStop()
            }
        }
        let wasRestarting = isRestarting
        let source = liveSettingsSource
        let wasApplying = applyingLiveSettings || wasRestarting
        if !wasApplying && pendingError == nil && hasSettingsDraft { settingsMessage = nil }
        if let restart = restartRequest {
            if pendingError == nil, status.phase == .stopped, status.sleepRestored, status.reasonCode == .requested {
                lastStatus = status
                if configuration?.closedLid == true, operations.guardianIsRunning(status) {
                    if guardianExitWaitSince == nil { guardianExitWaitSince = operations.now() }
                    if operations.now() - (guardianExitWaitSince ?? operations.now()) > 5 {
                        fail("The previous guardian has not exited. Wakecup could not apply the change.")
                    }
                    return
                }
                if let files { discardFinishedFiles(files) }
                if let limit = restart.deadline, operations.now() >= limit {
                    pendingError = Self.restartExpired
                } else {
                    phase = .idle
                    beginStart(restart: restart)
                    return
                }
            }
            cancelRestart()
        }
        draft = SessionSettingsDraft()
        pendingSettings = nil
        liveSettingsSource = nil
        display.clearError()
        finishDisplayAndReleaseAssertions()
        helperRequestID = nil
        lastStatus = status
        deadline = nil
        monitor = nil
        let recovered = needsRecovery && status.sleepRestored && status.phase == .stopped
        needsRecovery = status.ownsSleepChange && !status.sleepRestored
        phase = status.phase == .failed || needsRecovery ? .failed : .idle
        let notice: SessionMessage?
        if needsRecovery {
            notice = SessionMessage("%@ Restore normal sleep to continue.", arguments: [status.reason])
        } else if recovered {
            pendingError = nil
            notice = nil
        } else if let pendingError {
            notice = pendingError
        } else if wasRestarting && status.reasonCode == .expired {
            notice = Self.restartExpired
        } else if source == .reminder && status.reasonCode == .expired {
            notice = "The timer ended before Wakecup could extend the session."
        } else if phase == .idle && (status.reason.isEmpty || [.requested, .startupCancelled, .expired].contains(status.reasonCode)) {
            notice = wasRestarting ? "The mode could not restart. Wakecup has stopped." : nil
        } else {
            notice = status.reason.isEmpty ? "Session ended." : SessionMessage("Session ended: %@.", arguments: [status.reason])
        }
        let stoppedByPolicy = !wasRestarting && [.powerRestriction, .thermal].contains(status.reasonCode)
        message = !wasApplying || stoppedByPolicy ? notice : nil
        let finalNotice = finalizeStopNotice(notice)
        if wasApplying {
            rejectSettings(finalNotice ?? settingsMessage ?? Self.settingsFailure)
        } else if case .pending = settingsResult, !displaySettingsApplying {
            settingsResult = .rejected(finalNotice ?? Self.settingsFailure)
        }
        if status.sleepRestored, let files { discardFinishedFiles(files) }
        restoreSavedEndTime()
        publishTimerState()
        if source == .reminder { showRequested?() }
    }

    private func finishDisplayAndReleaseAssertions() {
        let id = configuration?.id
        display.finish { [resources] in resources.end(id: id) }
    }

    private func finalizeStopNotice(_ reason: SessionMessage?) -> SessionMessage? {
        guard let issue = interruptedSettingsAtStop else { return reason }
        interruptedSettingsAtStop = nil
        settingsResult = .partiallyApplied(issue)
        setSessionNotice(reason, includesSettingsResult: true)
        return sessionNotice?.message
    }

    private func fail(_ text: SessionMessage, requiresSleepConfirmation: Bool = false) {
        let source = liveSettingsSource
        let wasApplying = applyingLiveSettings || isRestarting
        message = wasApplying ? nil : text
        if case .pending = settingsResult { settingsResult = .rejected(text) }
        let notice = finalizeStopNotice(text) ?? text
        displaySettingsApplying = false
        pendingStart = nil
        // The handoff can already have been cancelled by the thermal cutoff.
        if text.cause == .thermalStop || isRestarting || phase == .active || phase == .stopping {
            draft = SessionSettingsDraft(time: EndTimeDraft.saved(in: defaults, now: currentDate))
        }
        cancelRestart()
        pendingSettings = nil
        liveSettingsSource = nil
        display.clearError()
        if busy, let files { try? sendGuardianStop(files) }
        finishDisplayAndReleaseAssertions()
        helperRequestID = nil
        deadline = nil
        monitor = nil
        needsRecovery = needsRecovery || requiresSleepConfirmation || (lastStatus?.ownsSleepChange == true && lastStatus?.sleepRestored != true)
        phase = .failed
        if wasApplying { rejectSettings(notice) }
        publishTimerState()
        if source == .reminder { showRequested?() }
    }

    private func inspectPreviousSession() {
        guard let previous = SessionRecoveryPlan(defaults: defaults, operations: operations) else { return }
        func adoptPreviousSession() {
            files = previous.files
            configuration = previous.configuration
            lastStatus = previous.status
        }
        switch previous.startup(using: operations) {
        case .ignore: break
        case .discard:
            discardFinishedFiles(previous.files)
        case .unreadable:
            adoptPreviousSession()
            if previous.status != nil { try? sendGuardianStop(previous.files) }
            fail("Could not read guardian state.", requiresSleepConfirmation: true)
        case .preparing:
            adoptPreviousSession()
            phase = .stopping
            authorizationFinishedAt = operations.now()
            resolveGuardianStartupTimeout(previous.files)
        case .stopGuardian:
            adoptPreviousSession()
            phase = .stopping
            do { try sendGuardianStop(previous.files) }
            catch { fail("Could not send the stop request to the guardian.", requiresSleepConfirmation: true) }
        case .interrupted:
            adoptPreviousSession()
            needsRecovery = true
            phase = .failed
            message = "The previous session was interrupted. Restore normal sleep before starting again."
        }
    }

    private func discardUnstartedFiles() -> Bool {
        guard let files, resources.discardUnstarted(files) else { return false }
        forgetSessionFiles(files)
        return true
    }

    private func discardFinishedFiles(_ finished: SessionFiles) {
        if resources.discardFinished(finished) { forgetSessionFiles(finished) }
    }

    private func forgetSessionFiles(_ removed: SessionFiles) {
        if defaults.string(forKey: "lastSession") == removed.url.path {
            defaults.removeObject(forKey: "lastSession")
        }
        if files === removed { files = nil }
    }

    private func refreshRecoveryStatus() -> Bool {
        guard let files, let status = try? operations.readGuardianStatus(files),
              status.phase.isTerminal else { return false }
        if status.sleepRestored {
            finish(status)
            return true
        }
        if status.ownsSleepChange, lastStatus?.phase != status.phase || lastStatus?.reason != status.reason {
            finish(status)
        }
        return false
    }

    private static let recoveryRequired = SessionMessage("Restore normal sleep first.", cause: .recoveryRequired)
    private static let recoveryFailure: SessionMessage = "Could not restore sleep. Try recovery again; if it still fails, use the manual recovery guide."
    private static let recoveryProgress: SessionMessage = "Restoring normal sleep…"

    @discardableResult
    func recover() -> SessionOperationResult {
        if recoveryInProgress { return .pending(Self.recoveryProgress) }
        guard !busy, !helper.working else { return .rejected("Wait until Wakecup has stopped.") }
        guard needsRecovery else { return .completed }
        guard let files else {
            message = Self.recoveryFailure
            return .rejected(Self.recoveryFailure)
        }
        settingsMessage = nil
        if refreshRecoveryStatus() { return .completed }
        let retry = SessionRecoveryPlan.retry(files, using: operations)
        let stopFailure: SessionMessage = "Could not send the stop request to the guardian."
        if retry == .confirmStartup {
            do {
                if try confirmGuardianDidNotStart(files, checkSystemSleep: true) {
                    finishCancelledStartup()
                    return .completed
                }
                message = Self.recoveryFailure
                return .rejected(Self.recoveryFailure)
            } catch {
                message = stopFailure
                return .rejected(stopFailure)
            }
        }
        if retry == .stopGuardian {
            do {
                try sendGuardianStop(files)
                recoveryStartedAt = operations.now()
                message = Self.recoveryProgress
                phase = .stopping
                return .pending(Self.recoveryProgress)
            } catch {
                message = stopFailure
                return .rejected(stopFailure)
            }
        }
        message = Self.recoveryProgress
        phase = .authorizing
        recoveryStartedAt = operations.now()
        authorizationFinishedAt = nil
        usingInstalledHelper = operations.usesInstalledHelper()
        if usingInstalledHelper { runInstalledHelper(files: files, restoreOnly: true) }
        else {
            let task = operations.authorization(files, true)
            authorization = task
            runAuthorization(task)
        }
        if phase == .failed { return .rejected(message ?? Self.recoveryFailure) }
        return needsRecovery ? .pending(waitingForPassword ? "Confirm the macOS authorization prompt." : Self.recoveryProgress) : .completed
    }

    func refreshLoginState() {
        let status = operations.loginItem.readStatus()
        loginEnabled = status == .enabled
        loginNeedsApproval = status == .requiresApproval
    }

    func toggleLogin() {
        refreshLoginState()
        setLoginEnabled(!loginEnabled)
    }

    func setLoginEnabled(_ enabled: Bool) {
        loginError = nil
        defer { refreshLoginState() }
        do {
            try operations.loginItem.setEnabled(enabled)
        } catch {
            loginError = operationNotice(SessionMessage("Could not change login at startup: %@",
                arguments: [error.localizedDescription]))
        }
    }

    func dismissLoginError() { loginError = nil }

    func prepareToQuit(completion: @escaping () -> Void) -> Bool {
        guard display.transitioning || isBacklightOff else { return false }
        stop()
        display.finish(completion: completion)
        return true
    }

    func quit() { stop(); quitRequested?() }
}
