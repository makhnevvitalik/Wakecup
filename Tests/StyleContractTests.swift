import AppKit
import SwiftUI

// Enforces the shared typographic contract and checks the native controls after
// SwiftUI has hosted them. No sleep session or global preferences are changed.
@main struct StyleContractTests {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        try checkErrorContrast()
        let referenceScale: [(NSFont, CGFloat)] = [
            (AppStyle.Font.body, 13), (AppStyle.Font.emphasizedBody, 13),
            (AppStyle.Font.controlLabel, 13), (AppStyle.Font.statusText, 13),
            (AppStyle.Font.supportingText, 12), (AppStyle.Font.secondaryAction, 12), (AppStyle.Font.metadata, 12),
            (AppStyle.Font.sectionTitle, 13), (AppStyle.Font.appName, 16),
            (AppStyle.Font.windowTitle, 20), (AppStyle.Font.primaryAction, 15)
        ]
        for (font, size) in referenceScale {
            try expect(font.pointSize == size, "Text role differs from the Lang Switcher scale")
        }
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let forbidden = try NSRegularExpression(pattern:
            #"NSFont\s*\(|(?:NSFont|Font)\.(?:systemFont|system|monospacedSystemFont|monospacedDigitSystemFont|custom)\s*\(|\.font\s*=\s*\.(?:systemFont|monospacedSystemFont|monospacedDigitSystemFont)\s*\(|\.font\s*\(\s*\.(?:system|title|body|caption|headline|subheadline|footnote)|pointSize:\s*[0-9]"#)
        for directory in ["Presentation", "App"] {
            let urls = FileManager.default.enumerator(at: root.appendingPathComponent(directory), includingPropertiesForKeys: nil)!
            for case let file as URL in urls where file.pathExtension == "swift" && file.lastPathComponent != "AppStyle.swift" {
                let source = try String(contentsOf: file, encoding: .utf8)
                let range = NSRange(source.startIndex..., in: source)
                try expect(forbidden.firstMatch(in: source, range: range) == nil,
                           "Choose an AppStyle text/icon role instead of a local font: " + file.lastPathComponent)
            }
        }
        let suite = "WakecupStyleTest-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = SessionModel(defaults: defaults)
        let window = NSWindow(contentRect: NSRect(x: 20, y: 20, width: MenuLayout.width, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = NSHostingController(rootView: WakecupLayoutFixture(model: model, updates: UpdateChecker(), showAbout: {}))
        defer { window.orderOut(nil) }
        window.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let controls = descendants(window.contentView!)
        guard let settings = controls.compactMap({ $0 as? NSPopUpButton }).first,
              let menu = settings.menu,
              let languages = menu.items.compactMap({ $0.submenu }).first,
              let presets = controls.compactMap({ $0 as? NSSegmentedControl }).first else {
            throw WakecupError(message: "Native menu controls are missing")
        }
        try expect(menu.items.dropFirst().first?.title == localized("Language")
                   && menu.items.suffix(2).map(\.title) == [localized("About Wakecup…"), localized("Quit Wakecup")],
                   "Language must be first and About and Quit must be last")
        try expect(settings.font?.isEqual(AppStyle.Font.body) == true, "Settings popup must use the body text role")
        try expect(menu.font.isEqual(AppStyle.Font.body), "Menu text must use the same role as setting labels")
        try expect(languages.font.isEqual(AppStyle.Font.body), "Language submenu must use the same menu text role")
        guard let formats = menu.item(withTitle: localized("Time remaining in menu bar"))?.submenu,
              let reminders = menu.item(withTitle: localized("Remind me before the session ends"))?.submenu else {
            throw WakecupError(message: "Timer submenus are missing")
        }
        try expect(formats.items.count == 2 && formats.items.first?.state == .on
                   && reminders.items.map(\.tag) == [0, 5, 10, 15, 30]
                   && reminders.items.first?.state == .on && reminders.items.last?.title == localizedFormat("%d min", 30),
                   "Offer two time formats and reminders up to 30 minutes")
        let english = Locale(identifier: "en_US")
        let finnish = Locale(identifier: "fi_FI")
        try expect(RemainingTimeFormat.compact.title(seconds: 3660) == localizedFormat("%dh", 2)
                   && RemainingTimeFormat.full.title(seconds: 3660, locale: english) == "1:01"
                   && RemainingTimeFormat.full.title(seconds: 3660, locale: finnish) == "1.01"
                   && RemainingTimeFormat.full.title(seconds: 1, locale: english) == "0:01"
                   && RemainingTimeFormat.full.title(seconds: 90000, locale: english) == "25:00"
                   && RemainingTimeFormat.full.title(seconds: nil) == "∞"
                   && RemainingTimeFormat.compact.title(seconds: nil) == "∞", "Localized menu-bar durations")
        guard let helperMenu = menu.items.first(where: { $0.title == localized("Closed-lid permission") })?.submenu,
              let password = helperMenu.item(withTitle: localized("Ask for a password each session")),
              let installed = helperMenu.item(withTitle: localized("Use installed helper")),
              let install = helperMenu.item(withTitle: localized(model.helperStatus.installed ? "Update helper…" : "Install helper…")),
              let explanation = helperMenu.item(withTitle: localized("Why install a helper?")) else {
            throw WakecupError(message: "Both permission modes, installation and explanation must appear in settings")
        }
        try expect(helperMenu.font.isEqual(AppStyle.Font.body), "Helper submenu must use the shared menu text role")
        try expect(password.state == (model.helperStatus.selected ? .off : .on)
                   && installed.state == (model.helperStatus.selected ? .on : .off)
                   && installed.isEnabled == (model.canSelectHelperMode && model.helperStatus.state == .ready)
                   && install.isEnabled == model.canChangeHelper && explanation.isEnabled,
                   "Permission-mode controls must reflect the actual helper state")

        try expect(presets.font?.isEqual(AppStyle.Font.controlLabel) == true, "Preset buttons must use the shared control role")
        let durationEditors = controls.compactMap { $0 as? NSTextField }.filter { $0.isEditable }
        try expect(durationEditors.count == 1, "The end-time input field must be visible")
        for editor in durationEditors {
            try expect(editor.font?.pointSize == AppStyle.Font.body.pointSize,
                       "Time input must use the body text size")
            try expect(editor.font.map { NSFontManager.shared.weight(of: $0) }
                       == NSFontManager.shared.weight(of: AppStyle.Font.body),
                       "Time input must use the regular body text weight")
        }
        let headings = controls.compactMap { $0 as? NSStackView }.filter {
            $0.identifier?.rawValue == "WakecupSectionHeading"
        }
        try expect(headings.count == 2, "Both card headings must use the shared heading component")
        var textOffsets: [CGFloat] = []
        for heading in headings {
            heading.layoutSubtreeIfNeeded()
            guard let icon = heading.arrangedSubviews.first as? NSImageView,
                  let label = heading.arrangedSubviews.last as? NSTextField else {
                throw WakecupError(message: "Section heading is missing its icon or text")
            }
            let iconFrame = heading.convert(icon.alignmentRect(forFrame: icon.frame), from: icon.superview)
            let textFrame = heading.convert(label.alignmentRect(forFrame: label.frame), from: label.superview)
            try expect(abs(iconFrame.midY - textFrame.midY) < 0.1,
                       "Heading icon and text must share the same vertical center: \(iconFrame), \(textFrame)")
            try expect(abs(textFrame.minX - iconFrame.maxX - MenuLayout.headingSpacing) < 0.1,
                       "Heading icon-to-text spacing must match the shared layout")
            try expect(abs(heading.frame.height - AppStyle.Layout.sectionHeaderHeight) < 0.1,
                       "Native heading must preserve the approved section height")
            try expect(label.font?.isEqual(AppStyle.Font.sectionTitle) == true,
                       "Native heading must use the section text role")
            textOffsets.append(textFrame.minX)
        }
        try expect(abs(textOffsets[0] - textOffsets[1]) < 0.1, "Card heading titles must share the same leading edge")
        let surfaces = MenuPanelController(model: model, updates: UpdateChecker(), statusButton: { nil })
        surfaces.showWindow()
        guard let settingsWindow = app.windows.first(where: { $0.title == localized("Wakecup Settings") }),
              let settingsContent = settingsWindow.contentView else {
            throw WakecupError(message: "Standalone window is unavailable with no status button")
        }
        try expect(settingsWindow.isVisible && settingsWindow.styleMask.contains(.titled),
                   "Manual opening must show the standalone window")
        try checkBackgroundFocusReset(in: settingsWindow)
        surfaces.showWindow()
        try expect(settingsWindow.isVisible && settingsWindow.contentView === settingsContent,
                   "Reopening must reuse the same window")
        surfaces.show()
        try expect(surfaces.isVisible && !settingsWindow.isVisible && settingsContent.window !== settingsWindow,
                   "The menu bar panel must take over the same content")
        try checkBackgroundFocusReset(in: settingsContent.window!)
        surfaces.showWindow()
        try expect(!surfaces.isVisible && settingsContent.window === settingsWindow,
                   "Opening the window must close the panel and return the shared content")
        settingsWindow.performClose(nil)
        try expect(!settingsWindow.isVisible, "The settings window must support normal closing")
        print("PASS: shared error contrast, text scale, menu order, aligned headings and both opening paths")
    }

    private static func checkErrorContrast() throws {
        let surfaces: [(String, NSColor)] = [
            ("card", AppStyle.Color.cardBackground), ("window", .windowBackgroundColor), ("field", .textBackgroundColor)
        ]
        let appearances: [NSAppearance.Name] = [
            .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua
        ]
        for name in appearances {
            var ratios: [(String, CGFloat)] = []
            NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                let text = luminance(AppStyle.Color.error)
                ratios = surfaces.map { surface, color in
                    let background = luminance(color)
                    return (surface, (max(text, background) + 0.05) / (min(text, background) + 0.05))
                }
            }
            try expect(ratios.count == surfaces.count, "Missing contrast measurements for \(name.rawValue)")
            for (surface, ratio) in ratios {
                try expect(ratio >= 4.5, "Error text on the \(surface) must reach 4.5:1 in \(name.rawValue), got \(ratio)")
            }
        }
    }

    private static func luminance(_ color: NSColor) -> CGFloat {
        let rgb = color.usingColorSpace(.sRGB)!
        func linear(_ channel: CGFloat) -> CGFloat {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }

    private static func checkBackgroundFocusReset(in window: NSWindow) throws {
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        guard let content = window.contentView,
              let gear = descendants(content).compactMap({ $0 as? AppStyle.SettingsMenuButton }).first else {
            throw WakecupError(message: "Settings button is unavailable")
        }
        try expect(window.makeFirstResponder(gear), "The settings button must accept focus")
        let point = content.convert(NSPoint(x: content.bounds.midX, y: content.bounds.maxY - 13), to: nil)
        let click = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        window.sendEvent(click)
        try expect(window.firstResponder === window, "Clicking the background must clear control focus")
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw WakecupError(message: message) }
    }
    private static func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
}
