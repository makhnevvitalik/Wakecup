// SPDX-FileCopyrightText: 2026 Vitalik Makhnev
// SPDX-License-Identifier: MIT AND LicenseRef-Commons-Clause-1.0

import AppKit

@MainActor
final class AboutContent {
    let view = NSView()
    let contentStack = NSStackView()
    let taglineLabel = NSTextField(wrappingLabelWithString: "")
    let statusLabel = NSTextField(wrappingLabelWithString: "")
    let updateButton: NSButton
    let refreshButton: NSButton
    let releaseButton: NSButton
    let installButton: NSButton
    let licensesButton: NSButton

    private let progressIndicator = NSProgressIndicator()
    private let refreshIndicator = NSProgressIndicator()
    private let checkActions = NSStackView()
    private let releaseActions = NSStackView()

    init(name: String, icon: NSImage, tagline: String, copyright: String,
         updateButton: NSButton, refreshButton: NSButton, releaseButton: NSButton, installButton: NSButton,
         gitHubButton: NSButton, licensesButton: NSButton, statusIdentifier: String) {
        self.updateButton = updateButton
        self.refreshButton = refreshButton
        self.releaseButton = releaseButton
        self.installButton = installButton
        self.licensesButton = licensesButton
        let windowWidth = AppStyle.AboutLayout.width
        let contentWidth = windowWidth - 2 * AppStyle.Layout.windowInset
        let windowContent = self.view

        let iconSize = AppStyle.AboutLayout.iconSize
        let iconView = NSImageView(image: AppStyle.Icon.brandImage(icon,
            size: NSSize(width: iconSize, height: iconSize)))
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: AppStyle.AboutLayout.iconSize),
            iconView.heightAnchor.constraint(equalToConstant: AppStyle.AboutLayout.iconSize)
        ])

        let copyrightLabel = NSTextField(labelWithString: copyright)
        copyrightLabel.font = AppStyle.Font.metadata
        copyrightLabel.textColor = .secondaryLabelColor

        taglineLabel.stringValue = tagline
        taglineLabel.isSelectable = false
        taglineLabel.font = AppStyle.Font.body
        taglineLabel.textColor = .secondaryLabelColor
        taglineLabel.preferredMaxLayoutWidth = contentWidth
        taglineLabel.lineBreakMode = .byWordWrapping

        AppStyle.configureCompactButton(updateButton)
        updateButton.keyEquivalent = "\r"
        updateButton.widthAnchor.constraint(equalToConstant: AppStyle.AboutLayout.updateButtonWidth).isActive = true

        gitHubButton.isBordered = false
        gitHubButton.contentTintColor = .linkColor
        gitHubButton.font = AppStyle.Font.secondaryAction

        licensesButton.isBordered = false
        licensesButton.contentTintColor = .linkColor
        licensesButton.font = AppStyle.Font.secondaryAction

        for indicator in [progressIndicator, refreshIndicator] {
            indicator.style = .spinning
            indicator.controlSize = .small
            indicator.isDisplayedWhenStopped = false
            indicator.isHidden = true
        }

        checkActions.orientation = .horizontal
        checkActions.alignment = .centerY
        checkActions.spacing = AppStyle.AboutLayout.actionSpacing
        checkActions.addArrangedSubview(updateButton)
        checkActions.addArrangedSubview(progressIndicator)

        statusLabel.isSelectable = false
        statusLabel.identifier = NSUserInterfaceItemIdentifier(statusIdentifier)
        statusLabel.font = AppStyle.Font.statusText
        statusLabel.preferredMaxLayoutWidth = contentWidth
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        statusLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: AppStyle.AboutLayout.statusHeight).isActive = true
        statusLabel.isHidden = true

        releaseButton.identifier = NSUserInterfaceItemIdentifier("WakecupAvailableRelease")
        releaseButton.isBordered = false
        releaseButton.contentTintColor = .linkColor
        releaseButton.font = AppStyle.Font.statusText
        releaseButton.alignment = .left
        releaseButton.cell?.lineBreakMode = .byTruncatingTail
        releaseButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        releaseButton.heightAnchor.constraint(greaterThanOrEqualToConstant: AppStyle.AboutLayout.statusHeight).isActive = true

        refreshButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        refreshButton.isBordered = false
        refreshButton.contentTintColor = .secondaryLabelColor
        refreshButton.identifier = NSUserInterfaceItemIdentifier("WakecupRefreshUpdate")
        refreshButton.keyEquivalent = "\r"
        refreshIndicator.identifier = NSUserInterfaceItemIdentifier("WakecupRefreshUpdateProgress")
        let refreshSlot = NSView()
        refreshSlot.widthAnchor.constraint(equalToConstant: 22).isActive = true
        refreshSlot.heightAnchor.constraint(equalToConstant: 20).isActive = true
        for indicatorOrButton in [refreshButton as NSView, refreshIndicator] {
            indicatorOrButton.translatesAutoresizingMaskIntoConstraints = false
            refreshSlot.addSubview(indicatorOrButton)
            NSLayoutConstraint.activate([
                indicatorOrButton.centerXAnchor.constraint(equalTo: refreshSlot.centerXAnchor),
                indicatorOrButton.centerYAnchor.constraint(equalTo: refreshSlot.centerYAnchor)
            ])
        }
        refreshButton.widthAnchor.constraint(equalTo: refreshSlot.widthAnchor).isActive = true
        refreshButton.heightAnchor.constraint(equalTo: refreshSlot.heightAnchor).isActive = true

        AppStyle.configureCompactButton(installButton)
        installButton.identifier = NSUserInterfaceItemIdentifier("WakecupInstallUpdate")
        installButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        installButton.isHidden = true

        let releaseSpacer = NSView()
        releaseSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        releaseActions.orientation = .horizontal
        releaseActions.alignment = .centerY
        releaseActions.spacing = 8
        [releaseButton, releaseSpacer, refreshSlot, installButton].forEach(releaseActions.addArrangedSubview)
        releaseActions.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        releaseActions.isHidden = true

        let name = AppStyle.makeAboutIdentityView(name: name,
                                             availableWidth: contentWidth - AppStyle.AboutLayout.iconSize
                                                 - AppStyle.AboutLayout.headerSpacing)
        let header = NSStackView(views: [iconView, name])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = AppStyle.AboutLayout.headerSpacing

        // Align the borderless button's title with the text labels above it.
        let licensesRow = NSView()
        licensesButton.translatesAutoresizingMaskIntoConstraints = false
        licensesRow.addSubview(licensesButton)
        NSLayoutConstraint.activate([
            licensesButton.leadingAnchor.constraint(equalTo: licensesRow.leadingAnchor, constant: -2),
            licensesButton.trailingAnchor.constraint(equalTo: licensesRow.trailingAnchor),
            licensesButton.topAnchor.constraint(equalTo: licensesRow.topAnchor),
            licensesButton.bottomAnchor.constraint(equalTo: licensesRow.bottomAnchor)
        ])
        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [licensesRow, gitHubButton, footerSpacer, copyrightLabel])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8

        footer.setCustomSpacing(14, after: licensesRow)
        [header, taglineLabel, checkActions, releaseActions, statusLabel, footer].forEach(contentStack.addArrangedSubview)
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = AppStyle.AboutLayout.contentSpacing
        contentStack.setCustomSpacing(12, after: taglineLabel)
        contentStack.setCustomSpacing(AppStyle.AboutLayout.statusFooterSpacing, after: statusLabel)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        windowContent.addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: windowContent.leadingAnchor, constant: AppStyle.Layout.windowInset),
            contentStack.trailingAnchor.constraint(equalTo: windowContent.trailingAnchor, constant: -AppStyle.Layout.windowInset),
            contentStack.topAnchor.constraint(equalTo: windowContent.topAnchor, constant: AppStyle.Layout.windowTopInset),
            taglineLabel.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            footer.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: windowContent.bottomAnchor, constant: -AppStyle.AboutLayout.bottomInset)
        ])
    }

    func showUpdates(hasRelease: Bool, checking: Bool, installing: Bool, showsFeedback: Bool) {
        checkActions.isHidden = hasRelease
        releaseActions.isHidden = !hasRelease
        updateButton.isHidden = hasRelease
        updateButton.isEnabled = !checking
        releaseButton.isHidden = !hasRelease
        refreshButton.isHidden = !hasRelease || checking
        refreshButton.isEnabled = !checking && !installing
        setProgress(progressIndicator, visible: checking && !hasRelease)
        setProgress(refreshIndicator, visible: checking && hasRelease)
        contentStack.setCustomSpacing(showsFeedback ? 4 : 14, after: hasRelease ? releaseActions : checkActions)
    }

    private func setProgress(_ progress: NSProgressIndicator, visible: Bool) {
        guard progress.isHidden == visible else { return }
        progress.isHidden = !visible
        if visible { progress.startAnimation(nil) }
        else { progress.stopAnimation(nil) }
    }

}
