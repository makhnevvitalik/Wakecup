import AppKit
import SwiftUI

// Offscreen only, with fake power/assertion/authorization operations.
@main struct ActiveDisplayControlLayoutTests {
    @MainActor static func main() {
        do { try run() }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    @MainActor private static func run() throws {
        let language = CommandLine.arguments[1]
        UserDefaults.standard.setVolatileDomain([AppLocalization.languageKey: language], forName: UserDefaults.argumentDomain)
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.finishLaunching()
        guard let resources = Bundle.main.resourceURL else { throw WakecupError(message: "Missing test bundle resources") }
        let translationsURL = resources.appendingPathComponent(language + ".lproj/Localizable.strings")
        let translationsData = try Data(contentsOf: translationsURL)
        let translations = try PropertyListSerialization.propertyList(from: translationsData, format: nil) as! [String: String]
        for key in ["Display backlight", "May turn off", "Keep on", "Backlight off", "Backlight shortcut", "Backlight turns off in %@", "%ld s", "Cancel backlight countdown", "Cancel turning off the backlight", "display.shortcut.summary", "Stop when hot", "thermal.stop.help", "Critical", "Serious", "Do not stop", "Disable stopping when hot?", "thermal.stop.disable.warning", "Disable stopping", "I accept the risk. Do not show this warning again."] {
            try expect(translations[key] != nil && localized(key) == translations[key], "Test must render the packaged language: \(key)")
        }
        let suite = "WakecupLiveDisplayLayout-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        var now: TimeInterval = 1000
        var operations = SessionOperations(now: { now }, readPower: { .init(onAC: true, percent: 80) },
            readSleepDisabled: { false }, startAssertions: { _ in }, stopAssertions: {},
            createFiles: { try SessionFiles.create(at: root.appendingPathComponent($0.id), configuration: $0) },
            guardianResponding: { _, _ in false }, authorization: { _, _ in .init(run: { _ in }, cancel: {}) },
            usesInstalledHelper: { false }, startHelper: { _, _, _ in },
            loginItem: .init(readStatus: { .notRegistered }, register: {}, unregister: {}, openSettings: {}),
            scheduleTicks: { _ in {} })
        operations.enterBacklight = { _, complete in complete(.success(()), true) }
        var pressShortcut: (() -> Void)?
        operations.registerDisplayShortcut = { _, handler in pressShortcut = handler }
        operations.unregisterDisplayShortcut = { pressShortcut = nil }
        var deferRestoration = false
        var completeRestoration: ((Result<Bool, Error>) -> Void)?
        operations.restoreBacklight = { _, complete in
            if deferRestoration { completeRestoration = complete }
            else { complete(.success(true)) }
        }
        let helper = PrivilegedHelperController(defaults: defaults, inspectInstallation: { .init(state: .missing) },
            requestInformation: { _ in })
        let model = SessionModel(defaults: defaults, operations: operations, helper: helper)
        model.editClosedLid(false)
        try model.setDisplayShortcut(DisplayShortcut(keyCode: 120, modifiers: DisplayShortcut.control))
        let content = WakecupLayoutFixture(model: model, updates: UpdateChecker(), showAbout: {})
            .background(Color(nsColor: .windowBackgroundColor)).tint(Color(AppStyle.Color.accent))
        let host = NSHostingController(rootView: content)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: MenuLayout.width, height: 400),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentViewController = host
        defer { model.stop(); window.orderOut(nil) }
        let shortcut = model.displayShortcut
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let assignedSize = host.view.fittingSize
        try model.setDisplayShortcut(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        try expect(host.view.fittingSize == assignedSize, "Assigning a shortcut must keep the same panel size")
        try model.setDisplayShortcut(shortcut)
        for preset in [180, 0] {
            model.stop(); model.selectEndTimePreset(preset); model.start()
            try expect(model.phase == .active, "Offscreen fixture did not start its fake timer")
            let deadline = model.deadline
            var baseline: NSSize?
            for mode: DisplayMode in [.mayTurnOff, .keepOn, .backlightOff, .keepOn, .mayTurnOff] {
                model.selectDisplayMode(mode)
                model.applySettingsDraft()
                if mode == .backlightOff {
                    try expect(model.backlightCountdown == 10, "Applying Backlight off must show a countdown")
                }
                for _ in 0..<3 {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
                    host.view.layoutSubtreeIfNeeded()
                }
                let size = host.view.fittingSize
                try expect(abs(size.width - MenuLayout.width) < 1, "Display control widened the menu")
                if let baseline { try expect(abs(size.height - baseline.height) < 1, "Display change moved or resized the active menu") }
                baseline = size
                host.view.setFrameSize(size); window.setContentSize(size)
                host.view.layoutSubtreeIfNeeded()
                let switches = descendants(host.view).compactMap { $0 as? NSSwitch }
                try expect(switches.count == 2, "Unified settings must retain lid and battery switches")
                let display = descendants(host.view).compactMap { $0 as? NSPopUpButton }
                    .first { $0.identifier?.rawValue == "WakecupDisplayMode" }
                let modes: [DisplayMode] = [.mayTurnOff, .keepOn, .backlightOff]
                try expect(display?.numberOfItems == 3 && display?.indexOfSelectedItem == modes.firstIndex(of: mode),
                           "Three-choice native picker must follow the applied mode")
                try expect(display?.itemArray.filter { $0.state == .on } == [display?.selectedItem].compactMap { $0 },
                           "Only the current display mode should have a checkmark")
                try expect(display?.isEnabled == true && display?.font?.isEqual(AppStyle.Font.controlLabel) == true,
                           "Active display picker remains enabled with the shared control font")
                let controls = descendants(host.view).compactMap { $0 as? NSControl }
                guard let display,
                      let shortcutButton = controls.first(where: { $0.identifier?.rawValue == "WakecupConfigureDisplayShortcut" }) else {
                    throw WakecupError(message: "Expected native display mode and shortcut controls")
                }
                let buttonFrame = host.view.convert(shortcutButton.bounds, from: shortcutButton)
                let popupFrame = host.view.convert(display.bounds, from: display)
                try expect(abs(buttonFrame.maxX - popupFrame.maxX) < 1 && popupFrame.width + 0.5 >= display.fittingSize.width,
                           "The display menu must fit its largest label and align with the shortcut button")
                try expect(switches.allSatisfy { abs(host.view.convert($0.bounds, from: $0).height - buttonFrame.height) < 1 },
                           "The switches and text buttons must use the same visible height")
                try expect(model.phase == .active && model.deadline == deadline, "Display choice changed the running timer")
                host.view.displayIfNeeded()
                if preset == 180, let image = host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds) {
                    host.view.cacheDisplay(in: host.view.bounds, to: image)
                    if let data = image.representation(using: .png, properties: [:]) {
                        try data.write(to: URL(fileURLWithPath: "/private/tmp/wakecup-active-display-\(language)-\(mode).png"))
                    }
                }
            }
        }
        let pickers = descendants(host.view).compactMap { $0 as? NSPopUpButton }
        guard let thermalPicker = pickers.first(where: { $0.identifier?.rawValue == "WakecupThermalStopLevel" }),
              let displayPicker = pickers.first(where: { $0.identifier?.rawValue == "WakecupDisplayMode" }) else {
            throw WakecupError(message: "Missing thermal or display selector on the main panel")
        }
        let thermalY = thermalPicker.convert(thermalPicker.bounds, to: nil).midY
        let displayY = displayPicker.convert(displayPicker.bounds, to: nil).midY
        try expect(thermalY > displayY, "The thermal stop setting must be above display controls")
        try expect(thermalPicker.itemTitles == ["Critical", "Serious", "Do not stop"].map(localized)
                   && thermalPicker.indexOfSelectedItem == 0, "The main panel must show all localized choices and select Critical by default")
        let deadlineBeforeSelection = model.deadline
        thermalPicker.selectItem(at: 1)
        thermalPicker.sendAction(thermalPicker.action, to: thermalPicker.target)
        try expect(model.selectedThermalStopLevel == .serious && model.thermalStopLevel == .critical
                   && model.showsSettingsActions, "The picker must stage the new threshold and show Apply")
        model.applySettingsDraft()
        try expect(model.thermalStopLevel == .serious && defaults.string(forKey: "thermalStopLevel") == "serious"
                   && model.deadline == deadlineBeforeSelection && !model.hasSettingsDraft,
                   "Applying the draft must save the threshold and preserve the running timer")

        try model.setDisplayShortcut(nil)
        guard let display = descendants(host.view).compactMap({ $0 as? NSPopUpButton })
            .first(where: { $0.identifier?.rawValue == "WakecupDisplayMode" }) else {
            throw WakecupError(message: "Missing display picker")
        }
        // Recreate a stale AppKit item mark, then reject a selection that needs a shortcut.
        display.selectItem(at: 2)
        display.item(at: 1)?.state = .on
        display.sendAction(display.action, to: display.target)
        try expect(display.indexOfSelectedItem == 0 && model.displayMode == .mayTurnOff,
                   "Cancelling shortcut setup must retain the applied mode")
        try expect(display.itemArray.map(\.state) == [.on, .off, .off],
                   "A rejected choice must leave exactly one checkmark")
        model.stop()
        let releaseURL = URL(string: "https://github.com/makhnevvitalik/Wakecup/releases/tag/v2.0.0")!
        let updates = UpdateChecker(currentVersion: { "1.0.0" }) { request, complete in
            UpdateFixtureTask {
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)
                let payload = #"{"tag_name":"v2.0.0","html_url":"\#(releaseURL.absoluteString)","assets":[{"name":"Wakecup-update.json","state":"uploaded","size":512},{"name":"Wakecup-2.0.0-universal.dmg","state":"uploaded","size":1024}]}"#
                complete(Data(payload.utf8), response, nil)
            }
        }
        var installationRequests = 0
        let installer = UpdateInstallation(model: model, prepare: { _ in
            installationRequests += 1
            throw UpdatePackage.Failure.launch
        }, openDiskImage: { _ in false })
        var openedURLs = [URL]()
        let about = AboutWindowController(updates: updates, installer: installer, openURL: { openedURLs.append($0) })
        let helperPresentation = HelperPresentation(activate: {}, settingsOwner: { nil })
        weak var panelSource: MenuPanelController?
        var helperInteraction = helperPresentation.interaction
        helperInteraction.leaveForExplanation = { panelSource?.leaveForAuxiliaryWindow() }
        let panelController = MenuPanelController(model: model, updates: updates, statusButton: { nil },
            showAbout: { about.show(returningTo: panelSource?.leaveForAuxiliaryWindow()) },
            helperInteraction: helperInteraction)
        panelSource = panelController
        panelController.show()
        try checkStandaloneThermalWarning(panel: panelController, model: model)
        let panelWindow = NSApp.windows.first(where: { $0.title == "Wakecup" && $0.isVisible })
        guard let panelWindow, let content = panelWindow.contentView,
              let shortcutControl = descendants(content).compactMap({ $0 as? NSButton }).first(where: {
                  $0.identifier?.rawValue == "WakecupConfigureDisplayShortcut"
              }), panelWindow.makeFirstResponder(shortcutControl) else {
            throw WakecupError(message: "The shortcut command must accept keyboard focus")
        }
        var standaloneResult: Bool?
        panelController.configureDisplayShortcut(requiresShortcut: false) { standaloneResult = $0 }
        let openWindows = NSApp.windows.filter(\.isVisible)
        guard let standalone = openWindows.first(where: { $0.title == localized("Backlight shortcut") }) else {
            throw WakecupError(message: "Expected a standalone shortcut editor from the menu bar")
        }
        try expect(!panelController.isVisible && standalone.sheetParent == nil && standalone.level == .normal
                   && !standalone.hidesOnDeactivate
                   && NSApp.modalWindow == nil && !openWindows.contains(where: { $0.title == localized("Wakecup Settings") }),
                   "The menu bar must present the shortcut editor by itself")
        panelController.show()
        try expect(!panelController.isVisible && standalone.isVisible, "The menu bar must raise the existing editor")
        panelController.reopen()
        try expect(standalone.isVisible && !NSApp.windows.contains(where: { $0.isVisible && $0.title == localized("Wakecup Settings") }),
                   "Reopening the application must raise the existing editor")
        standalone.performClose(nil)
        try expect(standaloneResult == false && !standalone.isVisible && panelController.isVisible
                   && panelWindow.firstResponder === shortcutControl,
                   "Cancel must release recording and restore the menu bar panel and its keyboard focus")
        guard let displayControl = descendants(content).compactMap({ $0 as? NSPopUpButton }).first(where: {
            $0.identifier?.rawValue == "WakecupDisplayMode"
        }), panelWindow.makeFirstResponder(displayControl) else {
            throw WakecupError(message: "The display mode picker must accept keyboard focus")
        }
        panelController.configureDisplayShortcut(requiresShortcut: true) { _ in }
        guard let setup = NSApp.windows.first(where: { $0.isVisible && $0.title == localized("Backlight shortcut") }) else {
            throw WakecupError(message: "Expected the first-use shortcut editor")
        }
        setup.performClose(nil)
        try expect(panelWindow.firstResponder === displayControl, "First-use setup must return focus to the mode picker")

        guard let gear = descendants(content).compactMap({ $0 as? AppStyle.SettingsMenuButton }).first,
              let menu = gear.menu,
              let helperMenu = menu.items.compactMap(\.submenu).first(where: { $0.item(withTitle: localized("Why install a helper?")) != nil }) else {
            throw WakecupError(message: "Expected the gear menu and helper submenu")
        }
        helperMenu.performActionForItem(at: helperMenu.indexOfItem(withTitle: localized("Why install a helper?")))
        guard let explanation = NSApp.windows.first(where: { $0.isVisible && $0.title == localized("Why install a helper?") }),
              let explanationBody = explanation.contentView,
              let closeExplanation = descendants(explanationBody).compactMap({ $0 as? NSButton }).first else {
            throw WakecupError(message: "Expected the independent helper explanation")
        }
        try expect(!panelController.isVisible, "The helper explanation must hide the menu bar panel")
        closeExplanation.performClick(nil)
        try expect(!explanation.isVisible && panelController.isVisible, "Closing the explanation must restore the menu bar panel")

        menu.performActionForItem(at: menu.indexOfItem(withTitle: localized("About Wakecup…")))
        guard let aboutWindow = NSApp.windows.first(where: { $0.isVisible && $0.title == localized("About Wakecup") }) else {
            throw WakecupError(message: "Expected the About window from the gear menu")
        }
        try expect(!panelController.isVisible, "About must hide the menu bar panel")
        aboutWindow.performClose(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        try expect(!aboutWindow.isVisible && panelController.isVisible, "Closing About must restore the menu bar panel")

        updates.check()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        try expect(updates.availableRelease?.canInstall == true, "The fixture must offer an installable update")
        guard let updateButton = descendants(content).compactMap({ $0 as? NSButton }).first(where: {
            $0.identifier?.rawValue == "WakecupShowUpdate"
        }), panelWindow.makeFirstResponder(updateButton) else {
            throw WakecupError(message: "The header's update action must expose a native, focusable button")
        }
        updateButton.performClick(nil)
        try expect(aboutWindow.isVisible && !panelController.isVisible && openedURLs.isEmpty,
                   "Activating the header button must open About without launching a browser")
        let install = aboutWindow.contentView.map(descendants)?.compactMap { $0 as? NSButton }
            .first { $0.identifier?.rawValue == "WakecupInstallUpdate" }
        try expect(install?.title == localized("Download and Install…") && install?.isEnabled == true
                   && install?.isHidden == false && installationRequests == 0,
                   "Opening About must show the update and wait for the user's Install click")
        aboutWindow.performClose(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        try expect(!aboutWindow.isVisible && panelController.isVisible && panelWindow.firstResponder === updateButton,
                   "Closing About must restore the panel and keyboard focus on the update button")

        for offset in [-9.5, 9.5] {
            let bounds = updateButton.bounds
            let point = updateButton.convert(NSPoint(x: bounds.midX, y: bounds.midY + offset), to: nil)
            guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                      timestamp: 0, windowNumber: panelWindow.windowNumber, context: nil, eventNumber: 0,
                      clickCount: 1, pressure: 1),
                  let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
                      timestamp: 0, windowNumber: panelWindow.windowNumber, context: nil, eventNumber: 0,
                      clickCount: 1, pressure: 0) else {
                throw WakecupError(message: "Could not create the update button mouse events")
            }
            NSApp.postEvent(up, atStart: true)
            panelWindow.sendEvent(down)
            try expect(aboutWindow.isVisible && !panelController.isVisible && openedURLs.isEmpty,
                       "Clicks at both edges of the 20 pt update button must open About")
            if offset > 0 {
                guard let releaseButton = aboutWindow.contentView.map(descendants)?.compactMap({ $0 as? NSButton })
                    .first(where: { $0.identifier?.rawValue == "WakecupAvailableRelease" }) else {
                    throw WakecupError(message: "Missing the release link in About")
                }
                releaseButton.performClick(nil)
                try expect(openedURLs == [releaseURL] && installationRequests == 0,
                           "Only the About release link opens the URL, through the test interceptor")
            }
            aboutWindow.performClose(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            try expect(!aboutWindow.isVisible && panelController.isVisible && panelWindow.firstResponder === panelWindow,
                       "Closing About after a mouse click must return the panel without control focus")
        }

        for (sourceMenu, item, title) in [
            (menu, "About Wakecup…", "About Wakecup"),
            (helperMenu, "Why install a helper?", "Why install a helper?")
        ] {
            panelController.showWindow()
            guard let firstSource = panelController.settingsSheetOwner() else {
                throw WakecupError(message: "Expected standalone settings before reopening an information window")
            }
            sourceMenu.performActionForItem(at: sourceMenu.indexOfItem(withTitle: localized(item)))
            guard let information = NSApp.windows.first(where: { $0.isVisible && $0.title == localized(title) }) else {
                throw WakecupError(message: "Expected the information window from standalone settings")
            }
            panelController.show()
            try expect(!firstSource.isVisible && panelController.isVisible, "Switching to the panel must hide standalone settings")
            sourceMenu.performActionForItem(at: sourceMenu.indexOfItem(withTitle: localized(item)))
            try expect(!panelController.isVisible && information.isVisible, "Reopening must raise the same information window")
            information.performClose(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            try expect(!information.isVisible && !firstSource.isVisible && panelController.isVisible,
                       "Closing a reused window must return to the most recent source")
        }

        panelController.showWindow()
        guard let owner = panelController.settingsSheetOwner() else {
            throw WakecupError(message: "Expected the existing settings window")
        }
        var editorAccepted: Bool?
        panelController.configureDisplayShortcut(requiresShortcut: false) { editorAccepted = $0 }
        guard let sheet = owner.attachedSheet else { throw WakecupError(message: "The shortcut editor must attach to settings") }
        try expect(NSApp.modalWindow == nil && sheet.sheetParent === owner, "The shortcut editor may only block settings")
        panelController.show()
        try expect(!panelController.isVisible && panelController.settingsSheetOwner() == nil && owner.attachedSheet === sheet,
                   "Reopening while a sheet is attached must retain its settings window and reject nesting")
        owner.endSheet(sheet, returnCode: .cancel)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        try expect(editorAccepted == false && panelController.settingsSheetOwner() === owner,
                   "Cancel must end editing and release the settings owner without replacing it")
        try checkThermalWarning(owner: owner, model: model)
        owner.close()

        let action = SessionActionsView(model: model)
        try model.setDisplayShortcut(DisplayShortcut(keyCode: 120, modifiers: DisplayShortcut.control))
        model.selectEndTimePreset(60)
        model.start()
        pressShortcut?()
        try expect(model.isBacklightOff, "The registered shortcut must darken the display in the running session")
        deferRestoration = true
        model.stop()
        try expect(model.isReturningControl && action.actionTitle == localized("Restoring brightness…"),
                   "A pending stop must tell the user when brightness is being restored")
        try expect(SessionFeedback.current(for: model, placement: .footer)?.style == .progress,
                   "Brightness restoration progress must remain in the footer")
        completeRestoration?(.failure(WakecupError(message: "Fake backlight failure")))
        try expect(action.actionTitle == localized("Restore brightness"), "A failed restoration must offer a retry")
        try expect(SessionFeedback.current(for: model, placement: .primaryAction)?.style == .error,
                   "A failed brightness recovery must show context near the retry button")
        model.restoreBrightness()
        try expect(action.actionTitle == localized("Restoring brightness…"), "A retry must retain the brightness action while pending")
        completeRestoration?(.success(true))
        try expect(action.actionTitle == localized("Start"), "A successful restoration must re-enable Start")
        deferRestoration = false
        model.selectDisplayMode(.backlightOff)
        model.start()
        now += 7
        model.tick()
        try expect(model.backlightCountdown == 3, "The test session must have three seconds left before blackout")
        let editor = DisplayShortcutEditor.present(model: model, owner: nil, requiresShortcut: false) { _ in }
        defer { editor.cancelPressed() }
        let becameKey = Notification(name: NSWindow.didBecomeKeyNotification, object: editor.window)
        let resignedKey = Notification(name: NSWindow.didResignKeyNotification, object: editor.window)
        editor.windowDidBecomeKey(becameKey)
        pressShortcut?()
        now += 12
        model.tick()
        try expect(model.backlightCountdown == nil && !model.isBacklightOff,
                   "The key editor must pause blackout and suppress the shortcut to darken")
        editor.windowDidResignKey(resignedKey)
        try expect(model.backlightCountdown == 10, "Leaving the editor must restart the full countdown")
        now += 3
        model.tick()
        try expect(model.backlightCountdown == 7, "The countdown must run while the editor remains open in the background")
        editor.windowDidBecomeKey(becameKey)
        try expect(model.backlightCountdown == nil, "Returning to the editor must pause the countdown again")
        editor.windowDidResignKey(resignedKey)
        pressShortcut?()
        try expect(model.isBacklightOff, "The configured shortcut must darken the screen while the editor is in the background")
        pressShortcut?()
        try expect(!model.isBacklightOff, "The configured shortcut must still restore brightness")
        print("PASS: editor opening, focus return, background countdown, global shortcut and display layout (\(language))")
    }
    @MainActor private static func checkStandaloneThermalWarning(panel: MenuPanelController, model: SessionModel) throws {
        guard let owner = NSApp.windows.first(where: { $0.title == "Wakecup" && $0.isVisible }),
              let content = owner.contentView,
              let picker = descendants(content).compactMap({ $0 as? NSPopUpButton }).first(where: {
                  $0.identifier?.rawValue == "WakecupThermalStopLevel"
              }) else { throw WakecupError(message: "Expected the thermal picker in the menu bar panel") }
        let originalLevel = model.thermalStopLevel
        model.start()
        try expect(model.phase == .active, "The standalone warning test needs an active session")
        let watchdog = Timer(timeInterval: 1, repeats: false) { _ in
            MainActor.assumeIsolated { if NSApp.modalWindow != nil { NSApp.abortModal() } }
        }
        RunLoop.main.add(watchdog, forMode: .modalPanel)
        defer { watchdog.invalidate() }

        picker.selectItem(at: 2)
        picker.sendAction(picker.action, to: picker.target)
        var stoppedWhileOpen = false
        DispatchQueue.main.async {
            model.stop()
            stoppedWhileOpen = model.phase == .idle
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let visible = NSApp.windows.filter(\.isVisible)
        guard let warning = visible.first(where: { window in
            window.contentView.map { descendants($0).compactMap { $0 as? NSButton }
                .contains(where: { $0.title == localized("Continue") }) } == true
        }), let warningContent = warning.contentView,
            let cancel = descendants(warningContent).compactMap({ $0 as? NSButton })
                .first(where: { $0.title == localized("Cancel") }),
            let confirm = descendants(warningContent).compactMap({ $0 as? NSButton })
                .first(where: { $0.title == localized("Continue") }) else {
            throw WakecupError(message: "Expected the standalone thermal warning")
        }
        try expectCompactThermalActions(cancel: cancel, confirm: confirm)
        try expect(stoppedWhileOpen && NSApp.modalWindow == nil && warning.sheetParent == nil && !panel.isVisible,
                   "A menu-bar warning must allow queued session commands without opening settings")
        try expect(model.thermalStopLevel == originalLevel, "Stopping while the warning is open keeps the selected threshold")
        panel.show()
        try expect(warning.isVisible && !panel.isVisible,
                   "Opening from the menu bar must raise the existing warning without opening the panel")
        panel.reopen()
        try expect(warning.isVisible && !panel.isVisible
                   && !NSApp.windows.contains(where: { $0.isVisible && $0.title == localized("Wakecup Settings") }),
                   "Reopening the app must raise the existing warning without opening settings")
        cancel.performClick(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        try expect(!warning.isVisible && panel.isVisible && model.requiresThermalStopConfirmation,
                   "Cancelling the standalone warning must restore the panel without saving consent")
    }

    @MainActor private static func checkThermalWarning(owner: NSWindow, model: SessionModel) throws {
        guard let view = owner.contentView,
              let picker = descendants(view).compactMap({ $0 as? NSPopUpButton }).first(where: {
                  $0.identifier?.rawValue == "WakecupThermalStopLevel"
              }) else { throw WakecupError(message: "Expected the thermal picker in settings") }
        let heading = localized("I accept the risk. Do not show this warning again.")
        let initialLevel = model.thermalStopLevel

        func select(_ index: Int) {
            picker.selectItem(at: index)
            picker.sendAction(picker.action, to: picker.target)
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        }

        func respond(_ title: String, remember: Bool) throws {
            guard let sheet = owner.attachedSheet, sheet.sheetParent === owner,
                  let content = sheet.contentView else {
                throw WakecupError(message: "Expected the thermal warning attached to settings")
            }
            let buttons = descendants(content).compactMap { $0 as? NSButton }
            guard let checkbox = buttons.first(where: { $0.title == heading }),
                  let cancel = buttons.first(where: { $0.title == localized("Cancel") }),
                  let confirm = buttons.first(where: { $0.title == localized("Disable stopping") }),
                  let button = buttons.first(where: { $0.title == localized(title) }) else {
                throw WakecupError(message: "Expected both warning controls")
            }
            try expectCompactThermalActions(cancel: cancel, confirm: confirm)
            try expect(checkbox.state == .off && checkbox.fittingSize.width <= checkbox.frame.width + 1,
                       "The translated checkbox must fit and start unchecked")
            checkbox.state = remember ? .on : .off
            if title == "Cancel" {
                let escape = "\u{1b}"
                try expect(button.keyEquivalent == escape, "Cancel must have Escape on every system and UI language")
                guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber,
                    context: nil, characters: escape, charactersIgnoringModifiers: escape, isARepeat: false, keyCode: 53) else {
                    throw WakecupError(message: "Could not construct the Escape event")
                }
                NSApp.sendEvent(event)
            } else {
                button.performClick(nil)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
            try expect(owner.attachedSheet == nil, "Responding to the warning must dismiss its sheet")
        }

        select(2)
        try expect(model.thermalStopLevel == initialLevel && picker.indexOfSelectedItem != 2,
                   "The menu must keep the applied threshold while confirmation is pending")
        try respond("Cancel", remember: true)
        try expect(model.thermalStopLevel == initialLevel && model.requiresThermalStopConfirmation,
                   "Cancel must discard the edited checkbox and keep the threshold")

        select(2)
        try respond("Disable stopping", remember: false)
        try expect(model.thermalStopLevel == .disabled && model.requiresThermalStopConfirmation && picker.indexOfSelectedItem == 2,
                   "Confirming without suppression must apply the new menu value and keep future warnings")

        select(0)
        select(2)
        try respond("Disable stopping", remember: true)
        select(0)
        select(2)
        try expect(owner.attachedSheet == nil && model.thermalStopLevel == .disabled,
                   "Explicitly suppressing the warning must apply subsequent selections directly")
        select(1)
    }

    @MainActor private static func expectCompactThermalActions(cancel: NSButton, confirm: NSButton) throws {
        for button in [cancel, confirm] {
            try expect(button.controlSize == .small && button.bezelStyle == .rounded
                       && button.font?.isEqual(AppStyle.Font.controlLabel) == true,
                       "Thermal warning actions must use the shared compact button style")
        }
        try expect(cancel.superview === confirm.superview && cancel.frame.maxX < confirm.frame.minX
                   && abs(cancel.frame.midY - confirm.frame.midY) < 0.5,
                   "Cancel must sit to the left of confirmation in the same row")
        try expect(cancel.keyEquivalent == "\u{1b}" && confirm.keyEquivalent != "\r",
                   "Escape must cancel and Return must not accept thermal risk by default")
    }

    private static func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    private static func expect(_ value: Bool, _ message: String) throws {
        guard value else { throw WakecupError(message: message) }
    }
}

private final class UpdateFixtureTask: UpdateRequestTask {
    private let complete: () -> Void

    init(complete: @escaping () -> Void) { self.complete = complete }
    func resume() { complete() }
    func cancel() {}
}
