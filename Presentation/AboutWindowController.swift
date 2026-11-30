import AppKit
import Combine
import SwiftUI

@MainActor
final class AboutWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var returnToSource: (() -> Void)?
    private var licenseWindow: NSWindow?
    private let updates: UpdateChecker
    private let installer: UpdateInstallationActions?
    private var installationObserver: AnyCancellable?
    private let openURL: (URL) -> Void
    private var languageObserver: AnyCancellable?
    private var updateObserver: AnyCancellable?
    private var content: AboutContent?
    private var manualState: UpdateChecker.State = .idle
    private var manualRequest: UUID?

    init(updates: UpdateChecker, installer: UpdateInstallationActions? = nil,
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
            if case .finished = self.manualState { self.manualState = .idle }
            DispatchQueue.main.async { [weak self] in self?.refreshPresentation() }
        }
        installationObserver = installer?.changes.sink { [weak self] _ in
            guard let self, self.window?.isVisible == true else { return }
            self.refreshPresentation()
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
        manualRequest = nil
        manualState = .idle
        installer?.clearFailure()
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
        let checking = manualState == .checking
        let checkTitle = localized("Check for Updates")
        content.updateButton.title = checking ? localized("Checking…") : checkTitle
        content.refreshButton.toolTip = checkTitle
        content.refreshButton.setAccessibilityLabel(checkTitle)

        let release = updates.availableRelease
        let releaseTitle = release.map { localizedFormat("%@ is available", $0.tag) }
        content.releaseButton.title = releaseTitle.map { $0 + " ↗" } ?? ""
        content.releaseButton.toolTip = releaseTitle
        content.releaseButton.setAccessibilityLabel(releaseTitle)
        content.releaseButton.setAccessibilityHelp(localized("View Release"))

        let installation = installer?.state(for: release) ?? .unavailable
        let manualFeedback = self.manualFeedback
        let installationFeedback = renderInstallation(installation, checking: checking,
                                                      hasManualFeedback: manualFeedback != nil, button: content.installButton)
        let feedback = installation == .working ? nil : installationFeedback ?? manualFeedback
        content.statusLabel.stringValue = feedback?.text ?? ""
        content.statusLabel.toolTip = feedback?.text
        content.statusLabel.textColor = feedback?.color ?? .secondaryLabelColor
        content.statusLabel.isHidden = feedback == nil
        let firstResponder = window?.firstResponder
        content.showUpdates(hasRelease: release != nil, checking: checking, installing: installation == .working,
                            showsFeedback: feedback != nil)
        if let window {
            if release != nil && firstResponder === content.updateButton && content.refreshButton.isEnabled {
                window.makeFirstResponder(content.refreshButton)
            } else if release == nil && firstResponder === content.refreshButton && content.updateButton.isEnabled {
                window.makeFirstResponder(content.updateButton)
            }
            AppStyle.sizeAboutWindow(window, to: content.contentStack)
        }
    }

    private struct Feedback {
        let text: String
        let color: NSColor
    }

    private func renderInstallation(_ state: UpdateInstallationState, checking: Bool,
                                    hasManualFeedback: Bool, button: NSButton) -> Feedback? {
        button.isHidden = state == .unavailable
        button.toolTip = nil
        switch state {
        case .unavailable:
            button.title = ""
            button.isEnabled = false
        case .working:
            button.title = localized("Preparing…")
            button.isEnabled = false
        case let .ready(route, restriction, failure):
            button.title = localized(route == .diskImage ? "Download DMG" : "Install")
            button.toolTip = route == .diskImage ? localized("Download and open DMG") : nil
            button.isEnabled = installer?.canStart == true
            if !button.isEnabled {
                return Feedback(text: localized("Stop Wakecup and restore normal sleep and brightness before updating."),
                                color: .secondaryLabelColor)
            }
            if !checking, let failure {
                let message: String
                switch failure {
                case .verification: message = "Could not verify the update. Try checking for updates again."
                case .preparation: message = "Could not prepare the update. Please try again."
                case .diskImage: message = "Could not download or open the DMG."
                }
                return Feedback(text: localized(message), color: .systemRed)
            }
            if let restriction, !checking && !hasManualFeedback {
                let message: String
                switch restriction {
                case .location: message = "Wakecup can’t replace the app in this location. Install the update from the DMG."
                case .launchPolicy: message = "macOS blocked this update. Use the DMG to install it manually."
                }
                return Feedback(text: localized(message), color: .secondaryLabelColor)
            }
        }
        return nil
    }

    @objc private func installUpdate() {
        guard let release = updates.availableRelease else { return }
        installer?.install(release)
    }

    @objc private func openGitHub() {
        returnToSource = nil
        window?.close()
        openURL(UpdateChecker.repositoryURL)
    }

    @objc private func openRelease() {
        guard let release = updates.availableRelease else { return }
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
        let refreshButton = NSButton(title: "", target: self, action: #selector(updateButtonPressed))
        let licensesButton = NSButton(title: localized("License…"), target: self, action: #selector(showLicenses))
        let releaseButton = NSButton(title: "", target: self, action: #selector(openRelease))
        let installButton = NSButton(title: "", target: self, action: #selector(installUpdate))
        let content = AboutContent(name: "Wakecup", icon: WakecupBrand.appIcon,
            tagline: localized("AI works. Your Mac stays wide awake."),
            copyright: copyrightText, updateButton: updateButton, refreshButton: refreshButton,
            releaseButton: releaseButton, installButton: installButton,
            gitHubButton: NSButton(title: "GitHub ↗", target: self, action: #selector(openGitHub)),
            licensesButton: licensesButton, statusIdentifier: "WakecupUpdateStatus")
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
        guard manualRequest == nil else { return }
        if case .ready(_, _, .verification) = installer?.state(for: updates.availableRelease) {
            installer?.clearFailure()
        }
        let request = UUID()
        manualRequest = request
        manualState = .checking
        refreshPresentation()
        updates.check { [weak self] result in
            guard let self, self.manualRequest == request else { return }
            self.manualRequest = nil
            self.manualState = .finished(result)
            self.refreshPresentation()
        }
    }

    private var manualFeedback: Feedback? {
        switch manualState {
        case .finished(.upToDate):
            return Feedback(text: localized("You’re up to date."), color: AppStyle.Color.success)
        case .finished(.notPublished):
            return Feedback(text: localized("The repository or a public release has not been published yet."),
                            color: .secondaryLabelColor)
        case .finished(.failure):
            return Feedback(text: localized("Could not check for updates"), color: .systemRed)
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
