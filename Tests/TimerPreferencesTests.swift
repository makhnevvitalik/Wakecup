import Foundation

@main struct TimerPreferencesTests {
    @MainActor static func main() async {
        let suite = "WakecupTimerPreferences-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("hidden", forKey: "remainingTimeFormat")
        defaults.set(60, forKey: "reminderMinutes")
        let preferences = TimerPreferences(defaults: defaults)
        precondition(preferences.format == .compact && preferences.reminderMinutes == 0,
                     "Removed choices must fall back to the visible defaults")
        var requests = 0
        var settingsOpened = 0
        var permissionState = TimerPreferences.NotificationPermission.notDetermined
        preferences.notificationPermission = { permissionState }
        preferences.openNotificationSettings = { settingsOpened += 1 }
        var allowed = false
        preferences.authorize = {
            requests += 1
            return allowed
        }
        let denied = await preferences.setReminder(minutes: 10)
        precondition(!denied && preferences.reminderMinutes == 0 && requests == 1 && settingsOpened == 0,
                     "Declining the initial prompt must not open settings")
        permissionState = .denied
        let retry = await preferences.setReminder(minutes: 10)
        precondition(!retry && preferences.reminderMinutes == 0 && requests == 1 && settingsOpened == 1,
                     "Only a new selection with a prior denial should open settings")
        permissionState = .notDetermined
        allowed = true
        let granted = await preferences.setReminder(minutes: 5)
        precondition(granted && preferences.reminderMinutes == 5 && requests == 2)
        permissionState = .authorized
        for minutes in [5, 10, 15, 30] {
            let saved = await preferences.setReminder(minutes: minutes)
            precondition(saved && TimerPreferences(defaults: defaults).reminderMinutes == minutes)
        }
        for minutes in [-1, 1, 7, 45, 60, 61] {
            let saved = await preferences.setReminder(minutes: minutes)
            precondition(!saved && preferences.reminderMinutes == 30)
        }
        precondition(requests == 2 && settingsOpened == 1, "Authorized changes must save directly")
        permissionState = .denied
        let revoked = await preferences.setReminder(minutes: 5)
        precondition(!revoked && TimerPreferences(defaults: defaults).reminderMinutes == 30 && settingsOpened == 2,
                     "Revoking access must preserve the previous interval")
        let disabled = await preferences.setReminder(minutes: 0)
        precondition(disabled && requests == 2 && settingsOpened == 2 && TimerPreferences(defaults: defaults).reminderMinutes == 0)
        var status: CheckedContinuation<TimerPreferences.NotificationPermission, Never>?
        preferences.notificationPermission = { await withCheckedContinuation { status = $0 } }
        let checking = Task { @MainActor in await preferences.setReminder(minutes: 10) }
        while status == nil { await Task.yield() }
        _ = await preferences.setReminder(minutes: 0)
        status?.resume(returning: .denied)
        _ = await checking.value
        precondition(settingsOpened == 2, "A stale denial must not open settings after Off")
        preferences.notificationPermission = { .notDetermined }
        var permission: CheckedContinuation<Bool, Never>?
        preferences.authorize = { await withCheckedContinuation { permission = $0 } }
        let pending = Task { @MainActor in await preferences.setReminder(minutes: 15) }
        while permission == nil { await Task.yield() }
        _ = await preferences.setReminder(minutes: 0)
        permission?.resume(returning: true)
        _ = await pending.value
        precondition(preferences.reminderMinutes == 0, "A late permission grant must not undo Off")
        print("PASS: reminder permission, cancellation, preset intervals and persistence")
    }
}
