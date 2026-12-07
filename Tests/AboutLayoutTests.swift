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
        try expect(content.bounds.width == 420 && (170...230).contains(content.bounds.height),
                   "The agreed About layout must fit the idle window at 420 pt")
        let controls = descendants(content)
        let fields = controls.compactMap { $0 as? NSTextField }
        guard let status = fields.first(where: { $0.identifier?.rawValue == "WakecupUpdateStatus" }),
              let installationStatus = fields.first(where: { $0.identifier?.rawValue == "WakecupInstallUpdateStatus" }),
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
              let gitHub = buttons.first(where: { $0.title == "GitHub ↗" })
        else { throw WakecupError(message: "Missing native checking controls") }
        let release = try button("WakecupAvailableRelease")
        let install = try button("WakecupInstallUpdate")
        let checkError = localized("Could not check for updates")
        let earlyDownloadError = localizedFormat("Could not download version %@.", "2.0.0")
        let earlyDownloadFailure = UpdateInstallationState.failed(.init(releaseTag: "v2.0.0", reason: .download))
        let installHelp = localized("After downloading the DMG file, Wakecup will open it and quit. Follow the instructions in the window that opens.")
        let releaseURL = URL(string: "https://github.com/makhnevvitalik/Wakecup/releases/tag/v2.0.0")!

        func answer(tag: String, hasDiskImage: Bool = false) {
            var assets: [[String: Any]] = [["name": "Wakecup-update.json", "state": "uploaded", "size": 512]]
            if hasDiskImage {
                assets.append(["name": "Wakecup-\(tag.dropFirst())-universal.dmg", "state": "uploaded", "size": 1024])
            }
            let payload: [String: Any] = [
                "tag_name": tag,
                "html_url": UpdateChecker.repositoryURL.absoluteString + "/releases/tag/" + tag,
                "assets": assets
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
        func topOffset(_ control: NSView) -> CGFloat { content.bounds.maxY - bounds(control).maxY }

        try expect(buttons.allSatisfy { $0.identifier?.rawValue != "WakecupDismissUpdateError" },
                   "Operation feedback in About does not have a separate dismiss action")
        try expect(buttons.allSatisfy { $0.identifier?.rawValue != "WakecupRefreshUpdate" },
                   "The text button must be the only update check action")
        let checkTop = topOffset(check)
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
        try expect(status.isHidden && check.isEnabled && !check.isHidden && !release.isHidden
                   && install.isHidden && installationStatus.isHidden && abs(topOffset(check) - checkTop) < 1,
                   "A release with a manifest but without a DMG only adds its link below the persistent check action")
        release.performClick(nil)
        try expect(openedURLs == [releaseURL], "The version link opens the offered release page")

        let availableHeight = window.frame.height
        check.performClick(nil)
        settle()
        try expect(!check.isEnabled && check.title == localized("Checking…")
                   && !release.isHidden && status.isHidden && window.frame.height == availableHeight,
                   "The check button shows progress without moving or hiding the release link")
        failCheck()
        try expect(!status.isHidden && status.stringValue == checkError && !release.isHidden
                   && bounds(status).minY >= bounds(release).maxY
                   && check.isEnabled, "A failed retry shows feedback under the check action and preserves the release")
        updates.check()
        answer(tag: "v2.0.0")
        try expect(status.isHidden && !release.isHidden, "A successful confirmation of the same release clears the old check error")
        check.performClick(nil)
        failCheck()
        window.close()
        controller.show()
        settle()
        try expect(status.isHidden && !check.isHidden, "Closing About clears manual feedback")

        updates.check()
        let longTag = "v9000000000000000000.9000000000000000000.9000000000000000000"
        answer(tag: longTag, hasDiskImage: true)
        try expect(!install.isHidden && !install.isEnabled && installer.requests.isEmpty && status.isHidden
                   && installationStatus.stringValue == localized("End your Wakecup session to install the update."),
                   "An ongoing session blocks installation and puts the agreed explanation in its card")
        installer.blocker = .helper
        settle()
        try expect(!install.isEnabled && installationStatus.stringValue
                   == localized("Wait for the helper operation to finish before installing the update."),
                   "The card must explain a different blocker even while installation remains disabled")
        installer.blocker = .recovery
        settle()
        try expect(!install.isEnabled && installationStatus.stringValue
                   == localized("Restore normal sleep and brightness before installing the update."),
                   "Recovery feedback must describe the action that actually unblocks installation")
        installer.blocker = nil
        settle()
        let row = [release, install].map(bounds)
        let cardContent = installationStatus.superview!
        try expect(row.allSatisfy { content.bounds.contains($0) && abs($0.midY - row[0].midY) <= 1 }
                   && row[0].maxX <= row[1].minX && row[1].maxY < bounds(check).minY
                   && release.superview?.superview === cardContent && install.superview?.superview === cardContent
                   && release.toolTip?.contains(longTag) == true && abs(topOffset(check) - checkTop) < 1,
                   "The release link and installation controls fit together inside their card: \(row)")
        updates.check()
        answer(tag: "v2.0.0", hasDiskImage: true)
        try expect(install.isEnabled && install.title == localized("Download and Install…")
                   && installationStatus.stringValue == installHelp
                   && install.frame.width >= install.intrinsicContentSize.width
                   && install.toolTip == localized("Download and open the DMG, then quit Wakecup."),
                   "A release with both files must offer direct DMG download and describe that Wakecup will quit")
        let installWidth = install.frame.width
        check.performClick(nil)
        failCheck()
        try expect(!status.isHidden && status.stringValue == checkError,
                   "A failed manual check must be visible before the next action")
        install.performClick(nil)
        try expect(installer.requests == ["v2.0.0"], "The install button requests the offered release")
        installer.state = earlyDownloadFailure
        settle()
        try expect(status.isHidden && !installationStatus.isHidden && installationStatus.stringValue == earlyDownloadError && install.isEnabled,
                   "A failed download reports the error next to its retry action")
        check.performClick(nil)
        install.performClick(nil)
        failCheck()
        installer.state = earlyDownloadFailure
        settle()
        try expect(status.isHidden && installationStatus.stringValue == earlyDownloadError && check.isEnabled,
                   "A manual response that arrives during a download must not restore its previous feedback")
        install.performClick(nil)
        settle()
        try expect(status.isHidden && installationStatus.stringValue == installHelp
                   && install.title == localized("Downloading…") && !install.isEnabled && !check.isEnabled
                   && install.frame.width == installWidth,
                   "Retrying the DMG replaces the error with progress in the same button")
        for (tag, hasDiskImage) in [("v3.0.0", true), ("v4.0.0", false), ("v1.0.0", false)] {
            updates.check()
            answer(tag: tag, hasDiskImage: hasDiskImage)
            try expect(!release.isHidden && release.title.contains("v2.0.0") && !install.isHidden
                       && install.title == localized("Downloading…") && !install.isEnabled && !check.isEnabled,
                       "Background result \(tag) must leave the current download visible")
            release.performClick(nil)
            try expect(openedURLs.last == releaseURL, "The link must open the version being downloaded")
        }
        updates.check()
        answer(tag: "v3.0.0", hasDiskImage: true)
        installer.state = earlyDownloadFailure
        settle()
        try expect(!release.isHidden && release.title.contains("v3.0.0") && !install.isHidden && install.isEnabled
                   && check.isEnabled && installationStatus.stringValue == earlyDownloadError,
                   "The card offers v3.0.0 and explains the failed v2.0.0 download")
        release.performClick(nil)
        try expect(openedURLs.last?.lastPathComponent == "v3.0.0", "The release link targets the available version")
        updates.check()
        answer(tag: "v4.0.0")
        try expect(!release.isHidden && release.title.contains("v4.0.0") && install.isHidden
                   && installationStatus.stringValue == earlyDownloadError,
                   "A link-only release still shows the result of the previous attempt")
        updates.check()
        answer(tag: "v1.0.0")
        try expect(release.isHidden && install.isHidden && !installationStatus.isHiddenOrHasHiddenAncestor
                   && installationStatus.stringValue == earlyDownloadError,
                   "The failure remains visible when discovery no longer offers any release")
        updates.check()
        answer(tag: "v3.0.0", hasDiskImage: true)
        install.performClick(nil)
        settle()
        try expect(installer.requests.last == "v3.0.0" && installationStatus.stringValue == installHelp
                   && install.title == localized("Downloading…"),
                   "A new attempt downloads the available release and replaces the previous failure")
        installer.state = .failed(.init(releaseTag: "v3.0.0", reason: .verification))
        settle()
        try expect(installationStatus.stringValue == localizedFormat("Could not verify the update to version %@.", "3.0.0"),
                   "The signature failure appears within the installation card")
        check.performClick(nil)
        try expect(installationStatus.stringValue == installHelp, "Checking clears the versioned error immediately")
        failCheck()
        try expect(status.stringValue == checkError && installationStatus.stringValue == installHelp,
                   "A new check replaces an old verification error with the current network error")
        check.performClick(nil)
        answer(tag: "v2.0.0", hasDiskImage: true)
        try expect(installationStatus.stringValue == installHelp, "Checking clears the verification failure")
        installer.state = .failed(.init(releaseTag: "v2.0.0", reason: .openDiskImage))
        settle()
        try expect(installationStatus.stringValue == localizedFormat("Could not open the disk image for version %@.", "2.0.0"),
                   "An image that cannot open describes a different failure from a download")
        window.close()
        controller.show()
        settle()
        try expect(install.isEnabled && status.isHidden && installationStatus.stringValue == installHelp,
                   "Closing About clears the download error")
        install.performClick(nil)
        window.close()
        installer.state = earlyDownloadFailure
        settle()
        controller.show()
        settle()
        try expect(installationStatus.stringValue == installHelp, "An error that occurred while About was closed stays dismissed")
        license.performClick(nil)
        settle()
        guard let licenses = app.windows.first(where: { $0.title == localized("Wakecup License") }),
              let licenseContent = licenses.contentView else { throw WakecupError(message: "License did not open") }
        try expect(!descendants(licenseContent).contains { $0 is NSPopUpButton || $0 is NSSegmentedControl },
                   "A single license must not have an empty third-party selector")
        try expect(Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "txt") == nil,
                   "Obsolete third-party notice must not remain bundled")
        print("PASS: About layout, update checks, download and quit action, and error recovery (\(language))")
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
    @Published var blocker: UpdateInstallationBlock? = .session
    @Published var state: UpdateInstallationState = .idle
    var changes: AnyPublisher<Void, Never> {
        $blocker.map { _ in () }.merge(with: $state.map { _ in () })
            .receive(on: DispatchQueue.main).eraseToAnyPublisher()
    }
    var requests: [String] = []
    func install(_ release: AvailableRelease) -> Bool {
        requests.append(release.tag)
        state = .downloading(release)
        return true
    }
    func clearFailure() {
        if case .failed = state { state = .idle }
    }
}
