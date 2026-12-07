import AppKit
import Combine
import SwiftUI

@MainActor
final class AboutWindowController: NSObject, NSWindowDelegate {
    private enum ManualCheck {
        case idle
        case checking(UUID)
        case finished(UpdateCheckResult)

        var isChecking: Bool {
            if case .checking = self { return true }
            return false
        }
    }

    private var window: NSWindow?
    private var returnToSource: (() -> Void)?
    private var licenseWindow: NSWindow?
    private let updates: UpdateChecker
    private let installer: UpdateInstallationActions
    private var installationObserver: AnyCancellable?
    private let openURL: (URL) -> Void
    private var languageObserver: AnyCancellable?
    private var updateObserver: AnyCancellable?
    private var content: AboutContent?
    private var displayedRelease: AvailableRelease?
    private var manualCheck: ManualCheck = .idle

    init(updates: UpdateChecker, installer: UpdateInstallationActions,
         openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.updates = updates
        self.installer = installer
        self.openURL = openURL
        super.init()
        languageObserver = AppLocalization.shared.$language.sink { [weak self] _ in
            DispatchQueue.main.async { self?.refreshPresentation() }
        }
        updateObserver = self.updates.$availableRelease.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            if case .finished = self.manualCheck { self.manualCheck = .idle }
            DispatchQueue.main.async { [weak self] in self?.refreshPresentation() }
        }
        installationObserver = installer.changes.sink { [weak self] _ in
            guard let self else { return }
            if self.window?.isVisible == true {
                self.refreshPresentation()
            } else {
                self.installer.clearFailure()
            }
        }
    }

    func show(returningTo source: (() -> Void)? = nil) {
        if window == nil { window = makeAboutWindow() }
        if let source { returnToSource = source }
        refreshPresentation()
        NSApp.activate(ignoringOtherApps: true)
        if let window {
            AppStyle.showWithoutInitialControlFocus(window)
        }
    }

    func windowWillClose(_ notification: Notification) {
        manualCheck = .idle
        installer.clearFailure()
        guard let returnToSource else { return }
        self.returnToSource = nil
        DispatchQueue.main.async { [weak self] in
            guard self?.window?.isVisible == false else { return }
            returnToSource()
        }
    }

    private func refreshPresentation() {
        window?.title = localized("About Wakecup")
        licenseWindow?.title = localized("Wakecup License")
        guard let content else { return }
        content.taglineLabel.stringValue = localized("AI works. Your Mac stays wide awake.")
        content.licensesButton.title = localized("License…")
        let checking = manualCheck.isChecking

        let installation = installer.state
        let downloadingRelease = installation.downloadingRelease
        let downloading = downloadingRelease != nil
        let release = downloadingRelease ?? updates.availableRelease
        displayedRelease = release
        let releaseTitle = release.map { localizedFormat("%@ is available", $0.tag) }
        content.releaseButton.title = releaseTitle.map { $0 + " ↗" } ?? ""
        content.releaseButton.toolTip = releaseTitle
        content.releaseButton.setAccessibilityLabel(releaseTitle)
        content.releaseButton.setAccessibilityHelp(localized("View Release"))

        content.updateButton.title = checking ? localized("Checking…") : localized("Check for Updates")
        content.updateButton.isEnabled = !checking && !downloading
        show(manualFeedback, in: content.statusLabel)
        let canInstall = release?.canInstall == true
        let feedback = renderInstallation(installation, canInstall: canInstall, button: content.installButton)
        show(feedback, in: content.installationLabel)
        content.showRelease(release != nil, showingFeedback: feedback != nil)
        if let window {
            AppStyle.sizeAboutWindow(window, to: content.contentStack)
        }
    }

    private struct Feedback {
        let text: String
        let color: NSColor
    }

    private func show(_ feedback: Feedback?, in label: NSTextField) {
        label.stringValue = feedback?.text ?? ""
        label.toolTip = feedback?.text
        label.textColor = feedback?.color ?? .secondaryLabelColor
        label.isHidden = feedback == nil
    }

    private func renderInstallation(_ state: UpdateInstallationState, canInstall: Bool, button: NSButton) -> Feedback? {
        let blocker = installer.blocker
        let downloading = state.downloadingRelease != nil
        button.isHidden = !canInstall
        button.title = downloading ? localized("Downloading…") : localized("Download and Install…")
        button.isEnabled = canInstall && !downloading && blocker == nil
        button.toolTip = button.isEnabled ? localized("Download and open the DMG, then quit Wakecup.") : nil
        if canInstall, !downloading, let blocker {
            return Feedback(text: installationBlockMessage(blocker), color: AppStyle.Color.stateDetailText)
        }
        if case let .failed(failure) = state {
            let version = String(failure.releaseTag.dropFirst())
            let message: String
            switch failure.reason {
            case .verification: message = localizedFormat("Could not verify the update to version %@.", version)
            case .download: message = localizedFormat("Could not download version %@.", version)
            case .openDiskImage: message = localizedFormat("Could not open the disk image for version %@.", version)
            }
            return Feedback(text: message, color: AppStyle.Color.error)
        }
        guard canInstall else { return nil }
        return Feedback(text: localized("After downloading the DMG file, Wakecup will open it and quit. Follow the instructions in the window that opens."),
                        color: AppStyle.Color.stateDetailText)
    }

    private func installationBlockMessage(_ blocker: UpdateInstallationBlock) -> String {
        switch blocker {
        case .session: localized("End your Wakecup session to install the update.")
        case .recovery: localized("Restore normal sleep and brightness before installing the update.")
        case .helper: localized("Wait for the helper operation to finish before installing the update.")
        }
    }

    @objc private func installUpdate() {
        guard let release = displayedRelease, installer.install(release) else { return }
        manualCheck = .idle
        refreshPresentation()
    }

    @objc private func openGitHub() {
        returnToSource = nil
        window?.close()
        openURL(UpdateChecker.repositoryURL)
    }

    @objc private func openRelease() {
        guard let release = displayedRelease else { return }
        openURL(release.url)
    }

    @objc private func showLicenses() {
        if licenseWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 540),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = localized("Wakecup License")
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 520, height: 380)
            window.contentViewController = NSHostingController(rootView: LicensesView())
            window.center()
            licenseWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        licenseWindow?.makeKeyAndOrderFront(nil)
    }

    private func makeAboutWindow() -> NSWindow {
        let updateButton = NSButton(title: localized("Check for Updates"), target: self,
                                    action: #selector(updateButtonPressed))
        let licensesButton = NSButton(title: localized("License…"), target: self, action: #selector(showLicenses))
        let releaseButton = NSButton(title: "", target: self, action: #selector(openRelease))
        let installButton = NSButton(title: "", target: self, action: #selector(installUpdate))
        let content = AboutContent(name: "Wakecup", icon: WakecupBrand.appIcon,
            tagline: localized("AI works. Your Mac stays wide awake."),
            copyright: copyrightText, updateButton: updateButton,
            releaseButton: releaseButton, installButton: installButton,
            gitHubButton: NSButton(title: "GitHub ↗", target: self, action: #selector(openGitHub)),
            licensesButton: licensesButton)
        self.content = content

        let window = AppStyle.InformationWindow(
            contentRect: NSRect(x: 0, y: 0, width: AppStyle.AboutLayout.width, height: 1),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = localized("About Wakecup")
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.contentView = content.view
        window.delegate = self
        AppStyle.sizeAboutWindow(window, to: content.contentStack)
        window.center()

        return window
    }

    private var copyrightText: String {
        (Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String ?? "© 2026 Vitalik Makhnev")
            .replacingOccurrences(of: "Copyright ", with: "")
    }

    @objc private func updateButtonPressed() {
        guard !manualCheck.isChecking, installer.state.downloadingRelease == nil else { return }
        installer.clearFailure()
        let request = UUID()
        manualCheck = .checking(request)
        refreshPresentation()
        updates.check { [weak self] result in
            guard let self, case let .checking(activeRequest) = self.manualCheck, activeRequest == request else { return }
            self.manualCheck = .finished(result)
            self.refreshPresentation()
        }
    }

    private var manualFeedback: Feedback? {
        switch manualCheck {
        case .finished(.upToDate):
            return Feedback(text: localized("You’re up to date."), color: AppStyle.Color.success)
        case .finished(.notPublished):
            return Feedback(text: localized("The repository or a public release has not been published yet."),
                            color: .secondaryLabelColor)
        case .finished(.failure):
            return Feedback(text: localized("Could not check for updates"), color: AppStyle.Color.error)
        case .idle, .checking, .finished(.updateAvailable):
            return nil
        }
    }

}

private struct LicensesView: View {
    @ObservedObject private var localization = AppLocalization.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(localized("Wakecup License")).font(Font(AppStyle.Font.windowTitle))
            Text(localized("Wakecup is licensed under the MIT License with the Commons Clause condition."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            LicenseDocumentView(text: documentText)
        }.font(Font(AppStyle.Font.body))
            .padding(.horizontal, AppStyle.Layout.windowInset).padding(.vertical, AppStyle.Layout.windowTopInset)
            .frame(minWidth: 470, minHeight: 330)
    }

    private var documentText: String {
        guard let url = Bundle.main.url(forResource: "LICENSE", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return localized("The license document is unavailable.")
        }
        return text
    }
}
