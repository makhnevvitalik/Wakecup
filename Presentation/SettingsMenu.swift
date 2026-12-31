import AppKit
import SwiftUI

struct SettingsMenu: NSViewRepresentable {
    let model: SessionModel
    let showAbout: () -> Void
    let showMCPSetup: () -> Void
    let helperInteraction: HelperInteraction
    let isMCPEnabled: () -> Bool
    let setMCPEnabled: (Bool) -> Void
    @ObservedObject private var localization = AppLocalization.shared

    func makeCoordinator() -> Coordinator {
        Coordinator(settings: self)
    }
    func makeNSView(context: Context) -> NSPopUpButton {
        let button = AppStyle.SettingsMenuButton(frame: .zero, pullsDown: true)
        button.menu = context.coordinator.makeMenu()
        (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        button.controlSize = .small
        button.font = AppStyle.Font.body
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.contentTintColor = .secondaryLabelColor
        updateNSView(button, context: context)
        return button
    }
    func updateNSView(_ button: NSPopUpButton, context: Context) {
        button.toolTip = localized("Settings")
        button.setAccessibilityLabel(localized("Settings"))
        context.coordinator.settings = self
        context.coordinator.refresh()
    }

    final class Coordinator: NSObject, NSMenuDelegate {
        var settings: SettingsMenu
        private var model: SessionModel { settings.model }
        private var helperInteraction: HelperInteraction { settings.helperInteraction }
        private let remainingItem = NSMenuItem()
        private let reminderItem = NSMenuItem()
        private let remainingMenu = NSMenu()
        private let reminderMenu = NSMenu()
        private let reminderWarning = NSMenuItem()
        private var permissionCheck: Task<Void, Never>?
        private let loginItem = NSMenuItem()
        private let menuBarItem = NSMenuItem()
        private let mcpItem = NSMenuItem(title: "MCP", action: nil, keyEquivalent: "")
        private let mcpEnabledItem = NSMenuItem()
        private let mcpSetupItem = NSMenuItem()
        private let languageItem = NSMenuItem()
        private let aboutItem = NSMenuItem()
        private let quitItem = NSMenuItem()
        private let languageMenu = NSMenu()
        private let helperMenu = NSMenu()
        private let mcpMenu = NSMenu()
        private let helperItem = NSMenuItem()
        private let passwordItem = NSMenuItem()
        private let installedItem = NSMenuItem()
        private let installItem = NSMenuItem()
        private let removeItem = NSMenuItem()
        private let helperExplanationItem = NSMenuItem()

        init(settings: SettingsMenu) { self.settings = settings }
        func makeMenu() -> NSMenu {
            let menu = NSMenu()
            menu.font = AppStyle.Font.body
            languageMenu.font = menu.font
            helperMenu.font = menu.font
            helperMenu.autoenablesItems = false
            passwordItem.action = #selector(selectPasswordMode)
            installedItem.action = #selector(selectHelperMode)
            installItem.action = #selector(installHelper)
            removeItem.action = #selector(removeHelper)
            helperExplanationItem.action = #selector(explainHelper)
            for item in [passwordItem, installedItem, installItem, removeItem, helperExplanationItem] { item.target = self }
            for item in [passwordItem, installedItem, .separator(), installItem, removeItem, .separator(), helperExplanationItem] { helperMenu.addItem(item) }
            helperItem.submenu = helperMenu
            menu.delegate = self
            let title = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            title.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: AppStyle.Icon.settingsPointSize, weight: .regular))
            menu.addItem(title)
            remainingMenu.font = menu.font
            reminderMenu.font = menu.font
            remainingItem.submenu = remainingMenu
            reminderItem.submenu = reminderMenu
            reminderWarning.target = self
            reminderWarning.action = #selector(openNotificationSettings)
            reminderWarning.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            for format in RemainingTimeFormat.allCases {
                let item = remainingMenu.addItem(withTitle: "", action: #selector(selectFormat(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = format.rawValue
            }
            for minutes in TimerPreferences.reminderChoices {
                let item = reminderMenu.addItem(withTitle: "", action: #selector(selectReminder(_:)), keyEquivalent: "")
                item.target = self
                item.tag = minutes
            }
            loginItem.action = #selector(toggleLogin)
            menuBarItem.action = #selector(toggleMenuBar)
            mcpMenu.font = menu.font
            mcpEnabledItem.action = #selector(toggleMCP)
            mcpSetupItem.action = #selector(openMCPSetup)
            for item in [mcpEnabledItem, mcpSetupItem] {
                item.target = self
                mcpMenu.addItem(item)
            }
            mcpItem.submenu = mcpMenu
            aboutItem.action = #selector(openAbout)
            quitItem.action = #selector(quit)
            for item in [loginItem, menuBarItem, aboutItem, quitItem] { item.target = self }
            for language in AppLanguage.allCases {
                let item = NSMenuItem(title: language.displayName, action: #selector(selectLanguage(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = language.rawValue
                languageMenu.addItem(item)
            }
            languageItem.submenu = languageMenu
            for item in [languageItem, loginItem, menuBarItem, remainingItem, reminderItem, helperItem, mcpItem, .separator(), aboutItem, quitItem] {
                menu.addItem(item)
            }
            refresh()
            return menu
        }
        func refresh() {
            let helper = model.helperStatus
            let preferences = model.timerPreferences
            remainingItem.title = localized("Time remaining in menu bar")
            for (item, format) in zip(remainingMenu.items, RemainingTimeFormat.allCases) {
                let example = format.title(seconds: 3660)
                switch format {
                case .compact: item.title = localizedFormat("Compact (%@)", example)
                case .full: item.title = localizedFormat("Full (%@)", example)
                }
                item.state = preferences.format == format ? .on : .off
            }
            reminderItem.title = localized("Remind me before the session ends")
            reminderWarning.title = localized("Allow notifications in macOS…")
            for item in reminderMenu.items where item !== reminderWarning {
                item.title = item.tag == 0 ? localized("Off") : localizedFormat("%d min", item.tag)
                item.state = item.tag == preferences.reminderMinutes ? .on : .off
            }
            loginItem.title = localized(model.loginNeedsApproval ? "Allow login item in macOS…" : "Open at Login")
            loginItem.state = model.loginEnabled ? .on : .off
            menuBarItem.title = localized("Show in Menu Bar")
            menuBarItem.state = model.showInMenuBar ? .on : .off
            mcpEnabledItem.title = localized("Enable MCP")
            mcpSetupItem.title = localized("How to connect MCP…")
            mcpEnabledItem.state = settings.isMCPEnabled() ? .on : .off
            languageItem.title = localized("Language")
            helperItem.title = localized("Closed-lid permission")
            passwordItem.title = localized("Ask for a password each session")
            passwordItem.state = helper.selected ? .off : .on
            passwordItem.isEnabled = model.canSetHelperMode(false)
            installedItem.title = localized("Use installed helper")
            installedItem.state = helper.selected ? .on : .off
            installedItem.isEnabled = model.canSetHelperMode(true)
            installItem.title = localized(helper.working ? "Changing helper…" : helper.installed ? "Update helper…" : "Install helper…")
            installItem.isEnabled = model.canChangeHelper
            removeItem.title = localized("Remove helper…")
            removeItem.isEnabled = model.canChangeHelper && helper.installed
            helperExplanationItem.title = localized("Why install a helper?")
            aboutItem.title = localized("About Wakecup…")
            quitItem.title = localized("Quit Wakecup")
            for item in languageMenu.items {
                item.state = item.representedObject as? String == AppLocalization.shared.language.rawValue ? .on : .off
            }
        }
        func menuWillOpen(_ menu: NSMenu) {
            model.refreshLoginState()
            model.refreshHelperStatus()
            refresh()
            checkNotificationPermission()
        }

        private func checkNotificationPermission() {
            permissionCheck?.cancel()
            permissionCheck = Task { @MainActor [weak self, preferences = model.timerPreferences] in
                let denied = await preferences.notificationPermission() == .denied
                guard let self, !Task.isCancelled else { return }
                if denied && reminderWarning.menu == nil {
                    reminderMenu.addItem(reminderWarning)
                } else if !denied && reminderWarning.menu != nil {
                    reminderMenu.removeItem(reminderWarning)
                }
            }
        }
        @objc private func selectPasswordMode() { model.setHelperMode(false) }
        @objc private func selectHelperMode() { model.setHelperMode(true) }
        @objc private func installHelper() { helperInteraction.changeInstallation(for: model, remove: false) }
        @objc private func removeHelper() { helperInteraction.changeInstallation(for: model, remove: true) }
        @objc private func explainHelper() { helperInteraction.showExplanation() }
        @objc private func selectFormat(_ sender: NSMenuItem) {
            guard let raw = sender.representedObject as? String, let format = RemainingTimeFormat(rawValue: raw) else { return }
            model.timerPreferences.format = format
            refresh()
        }

        @objc private func selectReminder(_ sender: NSMenuItem) {
            let minutes = sender.tag
            let preferences = model.timerPreferences
            Task { @MainActor [weak self] in
                if await preferences.setReminder(minutes: minutes) {
                    self?.refresh()
                } else {
                    self?.checkNotificationPermission()
                }
            }
        }

        @MainActor @objc private func openNotificationSettings() {
            model.timerPreferences.openNotificationSettings()
        }
        @objc private func toggleMCP() { settings.setMCPEnabled(!settings.isMCPEnabled()); refresh() }
        @objc private func openMCPSetup() { settings.showMCPSetup() }
        @objc private func toggleLogin() { model.toggleLogin() }
        @objc private func toggleMenuBar() { model.showInMenuBar.toggle(); refresh() }
        @objc private func openAbout() { settings.showAbout() }
        @objc private func selectLanguage(_ sender: NSMenuItem) {
            guard let raw = sender.representedObject as? String, let language = AppLanguage(rawValue: raw) else { return }
            AppLocalization.shared.select(language)
        }
        @objc private func quit() { model.quit() }
    }
}
