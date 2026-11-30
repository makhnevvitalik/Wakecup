import AppKit

@MainActor
struct UpdateFailurePrompt {
    var present: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }

    func confirmDiskImage(previousVersionRestored: Bool) -> Bool {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = localized("Could not finish installing the update.")
        alert.informativeText = localized(previousVersionRestored ?
            "The previous version of Wakecup was restored. To update, open the DMG and move Wakecup to Applications." :
            "To update, open the DMG and move Wakecup to Applications.")
        alert.addButton(withTitle: localized("Download and open DMG"))
        alert.addButton(withTitle: localized("Close")).keyEquivalent = "\u{1b}"
        return present(alert) == .alertFirstButtonReturn
    }

    func showDiskImageFailure() {
        let failure = NSAlert()
        failure.alertStyle = .warning
        failure.messageText = localized("Could not download or open the DMG.")
        failure.informativeText = localized("Try downloading the DMG from the release page.")
        failure.addButton(withTitle: localized("Close"))
        _ = present(failure)
    }

    func showPreservedBackup(_ backup: URL) {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = localized("Could not finish installing the update.")
        alert.informativeText = localized("Wakecup kept a copy of the previous version.")
        alert.addButton(withTitle: localized("Close"))
        alert.addButton(withTitle: localized("Show previous version"))
        if present(alert) == .alertSecondButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting([backup])
        }
    }

    func showDiskImageProgress(cancel: @escaping () -> Void) -> ModelessAlert {
        let progress = ModelessAlert()
        let alert = NSAlert()
        alert.messageText = localized("Preparing update…")
        alert.addButton(withTitle: localized("Cancel")).keyEquivalent = "\u{1b}"
        let spinner = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
        spinner.style = .spinning
        spinner.controlSize = .small
        alert.accessoryView = spinner
        progress.show(alert, onDismiss: cancel)
        spinner.startAnimation(nil)
        return progress
    }
}
