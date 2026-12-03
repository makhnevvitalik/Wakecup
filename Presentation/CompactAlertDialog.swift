import AppKit

// An explicit layout keeps compact actions in one row, independent of
// NSAlert's automatic decision to stack buttons vertically.
final class CompactAlertDialog: NSObject, NSWindowDelegate {
    let window: NSPanel
    let buttons: [NSButton]
    let accessoryView: NSView?
    private var completion: ((NSApplication.ModalResponse) -> Void)?

    init(alert: NSAlert, firstButtonIsDefault: Bool = true, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        self.completion = completion
        let width = AppStyle.CompactDialogLayout.width
        let inset = AppStyle.Layout.windowInset
        let textWidth = width - 2 * inset
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 300),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = alert.messageText
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace]
        window.hidesOnDeactivate = false

        let icon = NSImageView(image: alert.icon)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: AppStyle.CompactDialogLayout.iconSize),
            icon.heightAnchor.constraint(equalToConstant: AppStyle.CompactDialogLayout.iconSize)
        ])
        let title = NSTextField(labelWithString: alert.messageText)
        title.font = AppStyle.Font.windowTitle
        let titleStack = NSStackView(views: [title])
        titleStack.edgeInsets = NSEdgeInsets(top: AppStyle.CompactDialogLayout.titleTopInset, left: 0, bottom: 0, right: 0)
        let header = NSStackView(views: [icon, titleStack])
        header.orientation = .horizontal
        header.alignment = .top
        header.spacing = AppStyle.CompactDialogLayout.spacing

        let explanation = Self.label(alert.informativeText, font: AppStyle.Font.body, width: textWidth)
        if let sourceLabel = alert.accessoryView as? NSTextField {
            let label = Self.label(sourceLabel.stringValue, font: AppStyle.Font.supportingText, width: textWidth)
            label.textColor = .secondaryLabelColor
            label.identifier = sourceLabel.identifier
            accessoryView = label
        } else {
            accessoryView = alert.accessoryView
        }

        buttons = alert.buttons.enumerated().map { index, original in
            let button = NSButton(title: original.title, target: nil, action: nil)
            AppStyle.configureCompactButton(button)
            button.isEnabled = original.isEnabled
            button.keyEquivalent = index == 0 && firstButtonIsDefault ? "\r" : original.keyEquivalent
            button.tag = index
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            return button
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let actions = NSStackView(views: [spacer] + buttons.reversed().map { $0 as NSView })
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = AppStyle.CompactDialogLayout.buttonSpacing

        // Diagnostics can be much longer than the normal explanation. Keep
        // the action row visible instead of allowing the panel offscreen.
        let screenHeight = NSScreen.main?.visibleFrame.height ?? 800
        let chromeHeight = window.frame.height - window.contentLayoutRect.height
        let accessoryHeight = accessoryView.map { $0.fittingSize.height + AppStyle.CompactDialogLayout.spacing } ?? 0
        let reservedHeight = header.fittingSize.height + accessoryHeight
            + actions.fittingSize.height + 2 * AppStyle.CompactDialogLayout.spacing
            + AppStyle.Layout.windowTopInset + 3 * inset + chromeHeight
        let maximumTextHeight = max(40, min(AppStyle.CompactDialogLayout.maximumTextHeight, screenHeight - reservedHeight))
        var body: NSView = explanation
        if explanation.fittingSize.height > maximumTextHeight {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: textWidth, height: maximumTextHeight))
            scroll.drawsBackground = false
            scroll.borderType = .noBorder
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            explanation.setFrameSize(explanation.fittingSize)
            scroll.documentView = explanation
            scroll.widthAnchor.constraint(equalToConstant: textWidth).isActive = true
            scroll.heightAnchor.constraint(equalToConstant: maximumTextHeight).isActive = true
            let top = explanation.isFlipped ? 0 : explanation.frame.height - maximumTextHeight
            scroll.contentView.scroll(to: NSPoint(x: 0, y: top))
            body = scroll
        }
        var rows: [NSView] = [header, body]
        if let accessoryView { rows.append(accessoryView) }
        rows.append(actions)
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = AppStyle.CompactDialogLayout.spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: width),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: AppStyle.Layout.windowTopInset),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -inset),
            actions.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        window.contentView = content
        window.setContentSize(content.fittingSize)
        super.init()
        window.delegate = self
        for button in buttons { button.target = self; button.action = #selector(selectAction(_:)) }
        content.layoutSubtreeIfNeeded()
    }

    static func present(_ alert: NSAlert, on owner: NSWindow, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        CompactAlertDialog(alert: alert, completion: completion).beginSheet(on: owner)
    }

    func beginSheet(on owner: NSWindow) {
        owner.beginSheet(window) { [self] response in complete(response) }
        window.makeFirstResponder(nil)
    }

    @objc private func selectAction(_ sender: NSButton) {
        finish(NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + sender.tag))
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        finish(.cancel)
        return false
    }

    private func finish(_ response: NSApplication.ModalResponse) {
        if let owner = window.sheetParent {
            owner.endSheet(window, returnCode: response)
        } else {
            complete(response)
        }
    }

    private func complete(_ response: NSApplication.ModalResponse) {
        guard let completion else { return }
        self.completion = nil
        window.orderOut(nil)
        completion(response)
    }

    private static func label(_ text: String, font: NSFont, width: CGFloat) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = font
        field.isSelectable = false
        field.preferredMaxLayoutWidth = width
        let height = field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0,
            width: width, height: .greatestFiniteMagnitude)).height ?? font.pointSize
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        field.heightAnchor.constraint(equalToConstant: ceil(height)).isActive = true
        return field
    }
}
