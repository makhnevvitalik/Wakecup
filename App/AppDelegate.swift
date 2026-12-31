import AppKit
import Combine
import CoreServices

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = SessionModel()
    private lazy var automation = AutomationController(model: model)
    private var menuPanel: MenuPanelController!
    private let sleepHelp = SleepHelpWindowController(read: SleepDiagnosticsReader.read)
    private let mcpSetup = MCPSetupWindowController()
    private let updates = UpdateChecker()
    private lazy var installation = UpdateInstallation(model: model,
        prepare: { try await UpdateDownload.prepare(releaseTag: $0.tag, installedBundle: .main) },
        openDiskImage: { NSWorkspace.shared.open($0) })
    private lazy var about = AboutWindowController(updates: updates, installer: installation)
    var status: NSStatusItem!
    private lazy var reminders = ReminderNotifications()
    private let statusBadge = StatusBadge()
    private var statusIconObservation: AnyCancellable?
    private var languageObservation: AnyCancellable?
    private lazy var statusImages = Dictionary(uniqueKeysWithValues: StatusIconState.allCases.map {
        ($0, makeStatusIcon(state: $0))
    })

    func receiveAutomation(_ envelope: AutomationEnvelope) -> AutomationReply {
        automation.receive(envelope)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let launchEvent = NSAppleEventManager.shared().currentAppleEvent
        let launchedAtLogin = launchEvent?.eventID == kAEOpenApplication
            && launchEvent?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
                == keyAELaunchedAsLogInItem
        NSApp.setActivationPolicy(.accessory)
        model.quitRequested = { NSApp.terminate(nil) }
        let autosaveName = "Wakecup"
        let positionKey = "NSStatusItem Preferred Position " + autosaveName
        // Seed a visible position once; AppKit saves later positions chosen by the user.
        if UserDefaults.standard.object(forKey: positionKey) == nil {
            UserDefaults.standard.set(0, forKey: positionKey)
        }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.autosaveName = autosaveName
        status.isVisible = model.showInMenuBar
        status.button?.contentTintColor = nil
        status.button?.font = AppStyle.Font.menuBarCountdown
        status.button?.target = self
        status.button?.action = #selector(toggle)
        status.button?.toolTip = "Wakecup"
        if let button = status.button {
            statusBadge.frame = button.bounds
            statusBadge.autoresizingMask = [.width, .height]
            statusBadge.isHidden = true
            statusBadge.setAccessibilityElement(false)
            button.addSubview(statusBadge)
        }
        let helperPresentation = HelperPresentation(settingsOwner: { [weak self] in self?.menuPanel.settingsSheetOwner() })
        helperPresentation.observeRecovery(of: model)
        var helperInteraction = helperPresentation.interaction
        helperInteraction.dismissPanel = { [weak self] in self?.menuPanel.close() }
        helperInteraction.leaveForExplanation = { [weak self] in self?.menuPanel.leaveForAuxiliaryWindow() }
        menuPanel = MenuPanelController(model: model, updates: updates,
            statusButton: { [weak self] in self?.status?.button }, showHelp: { [weak self] in
                self?.menuPanel.close()
                self?.sleepHelp.show()
            }, showAbout: { [weak self] in
                guard let self else { return }
                self.about.show(returningTo: self.menuPanel.leaveForAuxiliaryWindow())
            }, showMCPSetup: { [weak self] in
                self?.menuPanel.close()
                self?.mcpSetup.show()
            }, configureDisplayShortcut: { [weak self] requiresShortcut, completion in
                guard let self else { completion(false); return }
                self.menuPanel.configureDisplayShortcut(requiresShortcut: requiresShortcut, completion: completion)
            }, helperInteraction: helperInteraction,
            isMCPEnabled: { [weak self] in self?.automation.mcpEnabled ?? false },
            setMCPEnabled: { [weak self] enabled in self?.automation.mcpEnabled = enabled })
        reminders.onAction = { [weak self] id in
            guard let self else { return }
            if let id, self.model.extendFromReminder(id) { return }
            self.show()
        }
        model.timerPreferences.authorize = { [weak self] in await self?.reminders.authorize() ?? false }
        model.timerPreferences.notificationPermission = { [weak self] in
            await self?.reminders.notificationPermission() ?? .notDetermined
        }
        model.timerPreferences.openNotificationSettings = ReminderNotifications.openSettings
        model.onReminderEvent = { [reminders, weak model] event in
            reminders.handle(event) { [weak model] id, accepted in
                model?.completeReminderSubmission(id, accepted: accepted) ?? false
            }
        }
        model.timerPreferences.formatDidChange = { [weak self] in self?.updateStatus() }
        model.statusDidChange = { [weak self] in self?.updateStatus() }
        model.showRequested = { [weak self] in self?.showSessionFeedback() }
        updateStatus()
        if CommandLine.arguments.contains("--status-diagnostics") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let item = self?.status else { return }
                print("Wakecup status: bundle=\(Bundle.main.bundleIdentifier ?? "unknown") visible=\(item.isVisible) frame=\(String(describing: item.button?.window?.frame)) image=\(String(describing: item.button?.image?.size))")
                fflush(stdout)
            }
        }
        statusIconObservation = updates.$availableRelease.map { $0 != nil }.removeDuplicates()
            .combineLatest(model.helperStatuses.map(\.updateRequired).removeDuplicates())
            .sink { [weak self] hasUpdate, helperNeedsUpdate in
                self?.updateStatusIcon(hasUpdate: hasUpdate, helperNeedsUpdate: helperNeedsUpdate)
            }
        languageObservation = AppLocalization.shared.$language.dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatus() }
        updates.startAutomaticChecks()
        Task.detached(priority: .utility) {
            guard let installed = UpdatePackage.Identity(bundle: .main),
                  UpdateImageCleanup.isInstalled(at: Bundle.main.bundleURL) else { return }
            UpdateImageCleanup.run(installed: installed)
        }
        if !launchedAtLogin, !CommandLine.arguments.contains("--automation-launch") { show() }
    }

    func updateStatus() {
        if let status, status.isVisible != model.showInMenuBar {
            status.isVisible = model.showInMenuBar
            if !model.showInMenuBar, menuPanel.isVisible {
                menuPanel.showWindow()
            }
        }
        let running = model.statusPhase == .active || model.isRestarting
        let title = running ? model.timerPreferences.format.title(seconds: model.remaining) : ""
        status?.length = title.isEmpty ? NSStatusItem.squareLength : NSStatusItem.variableLength
        status?.button?.title = title.isEmpty ? "" : " " + title
        updateStatusIcon(hasUpdate: updates.availableRelease != nil,
                         helperNeedsUpdate: model.helperStatus.updateRequired)
    }

    private func updateStatusIcon(hasUpdate: Bool, helperNeedsUpdate: Bool) {
        let notice = StatusIconNotice(needsBrightnessRecovery: model.needsBrightnessRecovery,
                                      needsSleepRecovery: model.needsRecovery,
                                      helperNeedsUpdate: helperNeedsUpdate, hasAppUpdate: hasUpdate)
        let state = StatusIconState(phase: model.isRestarting ? .active : model.statusPhase, notice: notice)
        guard let button = status?.button else { return }
        button.image = statusImages[state]
        statusBadge.color = state.badgeColor
        let description = localized(notice.titleKey)
        button.toolTip = description
        button.setAccessibilityLabel(description)
    }

    @objc func toggle() {
        model.refreshLoginState()
        menuPanel.isVisible ? menuPanel.close() : menuPanel.show()
    }
    private func showSessionFeedback() {
        guard !menuPanel.isVisible else { return }
        show()
    }

    func applicationDidBecomeActive(_ notification: Notification) { model.refreshLoginState() }
    func show() {
        model.refreshLoginState()
        menuPanel.showWindow()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        model.refreshLoginState()
        menuPanel.reopen()
        return false
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let reply = { DispatchQueue.main.async { sender.reply(toApplicationShouldTerminate: true) } }
        if installation.cancelPreparationForQuit(then: { [model] in
            if !model.prepareToQuit(completion: reply) { reply() }
        }) {
            return .terminateLater
        }
        return model.prepareToQuit(completion: reply) ? .terminateLater : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) { model.stop() }
}
