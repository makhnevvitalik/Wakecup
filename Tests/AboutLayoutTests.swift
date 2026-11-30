import AppKit
import Combine

// Uses process-local language defaults and fake update requests without starting a session.
@main struct AboutLayoutTests {
    @MainActor static func main() throws {
        let language = CommandLine.arguments[1]
        UserDefaults.standard.setVolatileDomain([AppLocalization.languageKey: language], forName: UserDefaults.argumentDomain)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        var requests: [UpdateChecker.Completion] = []
        let updates = UpdateChecker(currentVersion: { "1.0.0" }) { _, complete in
            requests.append(complete)
            return AboutUpdateRequest()
        }
        var openedURLs: [URL] = []
        let installer = AboutUpdateInstaller()
        let controller = AboutWindowController(updates: updates, installer: installer, openURL: { openedURLs.append($0) })
        controller.show()
        settle()
        guard let window = app.windows.first(where: { $0.title == localized("About Wakecup") }),
              let content = window.contentView else { throw WakecupError(message: "About did not open") }
        defer { app.windows.forEach { $0.orderOut(nil) } }
        try expect(content.bounds.width == AppStyle.AboutLayout.width && (170...230).contains(content.bounds.height),
                   "About must fit its content at the shared width")
        let controls = descendants(content)
        guard let status = controls.compactMap({ $0 as? NSTextField }).first(where: { $0.identifier?.rawValue == "WakecupUpdateStatus" }),
              let license = controls.compactMap({ $0 as? NSButton }).first(where: { $0.title == localized("License…") }) else {
            throw WakecupError(message: "About actions/status are missing")
        }
        try expect(controls.compactMap { $0 as? NSTextField }.allSatisfy { !$0.isSelectable && !$0.acceptsFirstResponder },
                   "Static About labels must not accept focus when the update button is disabled")
        try expect(status.isHidden, "An idle update status does not occupy a line")
        let name = controls.compactMap { $0 as? NSTextField }.first { $0.stringValue == "Wakecup" }!
        try expect(name.font?.isEqual(AppStyle.Font.windowTitle) == true, "About name must use the window title role")
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           let label = controls.compactMap({ $0 as? NSTextField }).first(where: { $0.stringValue == version }) {
            try expect(label.font?.isEqual(AppStyle.Font.metadata) == true, "About version must use the header metadata role")
            try expect(label.superview === name.superview && (label.superview as? NSStackView)?.orientation == .vertical
                       && content.convert(label.bounds, from: label).maxY <= content.convert(name.bounds, from: name).minY,
                       "The version must sit below the name")
        }
        guard let identity = name.superview as? NSStackView,
              let icon = controls.compactMap({ $0 as? NSImageView }).first(where: {
                  $0.frame.width == AppStyle.AboutLayout.iconSize
              }) else {
            throw WakecupError(message: "About header is missing its icon or identity")
        }
        let textBounds = identity.arrangedSubviews.reduce(NSRect.null) { bounds, label in
            bounds.union(content.convert(label.bounds, from: label))
        }
        let iconBounds = content.convert(icon.bounds, from: icon)
        try expect(abs(textBounds.midY - iconBounds.midY) < 1,
                   "The name and version must center as a block beside the icon")

        let links = controls.compactMap { $0 as? NSButton }.filter { $0.title == "GitHub ↗" || $0.title == localized("License…") }
        try expect(links.count == 2 && links.allSatisfy { $0.font?.isEqual(AppStyle.Font.secondaryAction) == true }, "All About links must share one role")
        let buttons = controls.compactMap { $0 as? NSButton }
        func button(_ identifier: String) throws -> NSButton {
            guard let control = buttons.first(where: { $0.identifier?.rawValue == identifier }) else {
                throw WakecupError(message: "Missing About control: \(identifier)")
            }
            return control
        }
        guard let check = buttons.first(where: { $0.title == localized("Check for Updates") }),
              let gitHub = buttons.first(where: { $0.title == "GitHub ↗" }),
              let spinner = controls.first(where: { $0.identifier?.rawValue == "WakecupRefreshUpdateProgress" })
        else { throw WakecupError(message: "Missing native checking controls") }
        let refresh = try button("WakecupRefreshUpdate")
        let release = try button("WakecupAvailableRelease")
        let install = try button("WakecupInstallUpdate")
        let checkError = localized("Could not check for updates")
        let preparationError = localized("Could not prepare the update. Please try again.")
        let releaseURL = URL(string: "https://github.com/makhnevvitalik/Wakecup/releases/tag/v2.0.0")!

        func answer(tag: String, signed: Bool = false) {
            let payload: [String: Any] = [
                "tag_name": tag,
                "html_url": UpdateChecker.repositoryURL.absoluteString + "/releases/tag/" + tag,
                "assets": signed ? [["name": "Wakecup-update.json"]] : []
            ]
            requests.last!(try! JSONSerialization.data(withJSONObject: payload),
                           HTTPURLResponse(url: UpdateChecker.latestReleaseAPIURL, statusCode: 200, httpVersion: nil, headerFields: nil), nil)
            settle()
        }

        func failCheck() {
            requests.last!(nil, nil, URLError(.notConnectedToInternet))
            settle()
        }

        func bounds(_ control: NSView) -> NSRect { content.convert(control.bounds, from: control) }

        try expect(buttons.allSatisfy { $0.identifier?.rawValue != "WakecupDismissUpdateError" },
                   "Operation feedback in About does not have a separate dismiss action")
        try expect(abs(bounds(gitHub).midY - bounds(license).midY) < 0.5, "GitHub and the license share the footer")
        updates.check()
        settle()
        try expect(check.isEnabled && status.isHidden && requests.count == 1,
                   "A background check does not alter the visible action")
        check.performClick(nil)
        settle()
        try expect(requests.count == 1 && !check.isEnabled && check.title == localized("Checking…") && status.isHidden,
                   "A manual request joins an in-flight check and shows progress on the button")
        failCheck()
        try expect(status.stringValue == checkError && !status.isHidden && check.isEnabled
                   && check.title == localized("Check for Updates"),
                   "A manual failure uses one consistent message and allows a retry")

        updates.check()
        failCheck()
        try expect(status.stringValue == checkError, "A failed background request must not replace feedback")
        updates.check()
        answer(tag: "v1.0.0")
        try expect(status.isHidden, "A successful background check clears the previous failure even without a release")

        check.performClick(nil)
        answer(tag: "v1.0.0")
        try expect(status.stringValue == localized("You’re up to date."), "Manual checks report an up-to-date version")
        check.performClick(nil)
        requests.last!(nil, HTTPURLResponse(url: UpdateChecker.latestReleaseAPIURL,
                        statusCode: 404, httpVersion: nil, headerFields: nil), nil)
        settle()
        try expect(status.stringValue == localized("The repository or a public release has not been published yet."),
                   "Manual checks report that there are no published releases")
        check.performClick(nil)
        failCheck()
        updates.check()
        answer(tag: "v2.0.0")
        try expect(status.isHidden && !release.isHidden && !refresh.isHidden && refresh.isEnabled
                   && check.isHidden && install.isHidden,
                   "A successful background check clears the failure and shows the compact release row")
        release.performClick(nil)
        try expect(openedURLs == [releaseURL], "The version link opens the offered release page")

        let availableHeight = window.frame.height
        refresh.performClick(nil)
        settle()
        try expect(refresh.isHidden && !spinner.isHidden && status.isHidden && window.frame.height == availableHeight,
                   "The progress indicator replaces the refresh icon without moving the release row")
        failCheck()
        try expect(!status.isHidden && status.stringValue == checkError && !release.isHidden
                   && !refresh.isHidden && refresh.isEnabled, "A failed retry preserves the confirmed release and the refresh action")
        updates.check()
        answer(tag: "v2.0.0")
        try expect(status.isHidden && !release.isHidden, "A successful confirmation of the same release clears the old check error")
        refresh.performClick(nil)
        failCheck()
        window.close()
        controller.show()
        settle()
        try expect(status.isHidden && !refresh.isHidden, "Closing About clears manual feedback")

        updates.check()
        let longTag = "v9000000000000000000.9000000000000000000.9000000000000000000"
        answer(tag: longTag, signed: true)
        try expect(!install.isHidden && !install.isEnabled && installer.requests.isEmpty
                   && status.stringValue == localized("Stop Wakecup and restore normal sleep and brightness before updating."),
                   "An ongoing session blocks installation and explains how to continue")
        installer.canStart = true
        settle()
        let row = [release, refresh, install].map(bounds)
        let linkLeading = content.convert(release.alignmentRect(forFrame: release.frame), from: release.superview).minX
        let tagline = controls.compactMap { $0 as? NSTextField }.first {
            $0.stringValue == localized("AI works. Your Mac stays wide awake.")
        }!
        let taglineLeading = content.convert(tagline.alignmentRect(forFrame: tagline.frame), from: tagline.superview).minX
        try expect(row.allSatisfy { content.bounds.contains($0) && abs($0.midY - row[0].midY) <= 1 }
                   && row[0].maxX <= row[1].minX && row[1].maxX <= row[2].minX
                   && abs(linkLeading - taglineLeading) < 1 && release.toolTip?.contains(longTag) == true,
                   "A long version and all three actions must fit and align in one row: \(row), link \(linkLeading), tagline \(taglineLeading)")
        updates.check()
        answer(tag: "v2.0.0", signed: true)
        try expect(install.isEnabled && install.title == localized("Install"), "A signed install requires a click")
        install.performClick(nil)
        try expect(installer.requests == ["v2.0.0"], "The install button requests the offered release")
        installer.state = .ready(route: .replacement, restriction: nil, failure: .preparation)
        settle()
        try expect(!status.isHidden && status.stringValue == preparationError && install.isEnabled,
                   "A failed installation reports the error next to its retry action")
        updates.check()
        answer(tag: "v2.0.0", signed: true)
        try expect(status.stringValue == preparationError, "A successful check on the same release cannot resolve an installation error")
        install.performClick(nil)
        settle()
        try expect(status.isHidden && install.title == localized("Preparing…") && !install.isEnabled && !refresh.isEnabled,
                   "Retrying installation replaces the error with progress")
        installer.state = .ready(route: .diskImage, restriction: .location, failure: nil)
        settle()
        try expect(install.title == localized("Download DMG") && install.toolTip == localized("Download and open DMG")
                   && status.stringValue == localized("Wakecup can’t replace the app in this location. Install the update from the DMG."),
                   "The compact DMG action explains the fallback")
        install.performClick(nil)
        try expect(installer.requests == ["v2.0.0", "v2.0.0", "v2.0.0"], "DMG uses the same release and installation entry point")
        installer.state = .ready(route: .diskImage, restriction: .location, failure: .diskImage)
        settle()
        try expect(status.stringValue == localized("Could not download or open the DMG."),
                   "A DMG failure replaces the fallback hint in the same line")
        window.close()
        controller.show()
        settle()
        try expect(install.isEnabled && status.stringValue == localized("Wakecup can’t replace the app in this location. Install the update from the DMG."),
                   "Closing the window clears the attempt's error and reveals the current fallback condition")
        installer.state = .ready(route: .diskImage, restriction: .launchPolicy, failure: nil)
        settle()
        try expect(install.isEnabled && install.title == localized("Download DMG")
                   && status.stringValue == localized("macOS blocked this update. Use the DMG to install it manually."),
                   "A macOS launch policy denial explains why the update needs the DMG")
        license.performClick(nil)
        settle()
        guard let licenses = app.windows.first(where: { $0.title == localized("Wakecup License") }),
              let licenseContent = licenses.contentView else { throw WakecupError(message: "License did not open") }
        try expect(!descendants(licenseContent).contains { $0 is NSPopUpButton || $0 is NSSegmentedControl },
                   "A single license must not have an empty third-party selector")
        try expect(Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "txt") == nil,
                   "Obsolete third-party notice must not remain bundled")
        try checkRecoveryDiskImageAction()
        print("PASS: About layout, update checks, signed-install actions and rollback DMG prompt (\(language))")
    }
    @MainActor private static func checkRecoveryDiskImageAction() throws {
        var dialogs: [NSAlert] = []
        var choice = NSApplication.ModalResponse.alertSecondButtonReturn
        let prompt = UpdateFailurePrompt(present: { alert in
            dialogs.append(alert)
            return choice
        })

        try expect(!prompt.confirmDiskImage(previousVersionRestored: true),
                   "Closing the alert must not authorize a download")
        try expect(dialogs.first?.buttons.map(\.title) == [localized("Download and open DMG"), localized("Close")],
                   "The rollback dialog must offer a primary DMG action and Close")
        try expect(dialogs.first?.informativeText == localized("The previous version of Wakecup was restored. To update, open the DMG and move Wakecup to Applications."),
                   "The dialog must explain that the previous version was restored")
        choice = .alertFirstButtonReturn
        try expect(prompt.confirmDiskImage(previousVersionRestored: true),
                   "The primary action must authorize the worker to start the download")

        var cancellations = 0
        let progress = prompt.showDiskImageProgress { cancellations += 1 }
        guard let window = progress.window, let content = window.contentView,
              let cancel = descendants(content).compactMap({ $0 as? NSButton }).first(where: {
                  $0.title == localized("Cancel")
              }) else {
            throw WakecupError(message: "The progress window must expose Cancel")
        }
        try expect(cancel.keyEquivalent == "\u{1b}", "Escape must cancel the download")
        cancel.performClick(nil)
        try expect(cancellations == 1 && !window.isVisible, "Cancel closes progress and cancels the download once")

        let dismissed = prompt.showDiskImageProgress { cancellations += 1 }
        dismissed.window?.close()
        try expect(cancellations == 2, "Closing the progress window must also cancel the download")

        let completed = prompt.showDiskImageProgress { cancellations += 1 }
        completed.close()
        try expect(cancellations == 2, "The worker closing progress after completion must not cancel")

        prompt.showDiskImageFailure()
        try expect(dialogs.last?.messageText == localized("Could not download or open the DMG."),
                   "A failed download or open must explain where to get the DMG")
    }

    private static func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.15)) }
    private static func descendants(_ view: NSView) -> [NSView] {
        let children = (view as? NSStackView)?.arrangedSubviews ?? view.subviews
        return [view] + children.flatMap(descendants)
    }
    private static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw WakecupError(message: message) }
    }
}

private final class AboutUpdateRequest: UpdateRequestTask {
    func resume() {}
    func cancel() {}
}

@MainActor
private final class AboutUpdateInstaller: UpdateInstallationActions {
    @Published var canStart = false
    @Published var state: UpdateInstallationState = .ready(route: .replacement, restriction: nil, failure: nil)
    var changes: AnyPublisher<Void, Never> {
        $canStart.map { _ in () }.merge(with: $state.map { _ in () })
            .receive(on: DispatchQueue.main).eraseToAnyPublisher()
    }
    var requests: [String] = []
    func state(for release: AvailableRelease?) -> UpdateInstallationState {
        release?.canInstall == true ? state : .unavailable
    }
    func install(_ release: AvailableRelease) {
        requests.append(release.tag)
        state = .working
    }
    func clearFailure() {
        if case let .ready(route, restriction, _) = state {
            state = .ready(route: route, restriction: restriction, failure: nil)
        }
    }
}
