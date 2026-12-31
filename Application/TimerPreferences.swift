import Foundation

enum RemainingTimeFormat: String, CaseIterable {
    case compact, full
}

final class TimerPreferences {
    enum NotificationPermission { case notDetermined, authorized, denied }

    static let reminderChoices = [0, 5, 10, 15, 30]
    private let defaults: UserDefaults
    var formatDidChange: (() -> Void)?
    var reminderDidChange: (() -> Void)?
    var authorize: @MainActor () async -> Bool = { false }
    var notificationPermission: @MainActor () async -> NotificationPermission = { .notDetermined }
    var openNotificationSettings: @MainActor () -> Void = {}
    private var requestID = UUID()

    var format: RemainingTimeFormat {
        didSet {
            defaults.set(format.rawValue, forKey: "remainingTimeFormat")
            formatDidChange?()
        }
    }
    private(set) var reminderMinutes: Int

    init(defaults: UserDefaults) {
        self.defaults = defaults
        format = defaults.string(forKey: "remainingTimeFormat").flatMap(RemainingTimeFormat.init) ?? .compact
        let minutes = defaults.integer(forKey: "reminderMinutes")
        reminderMinutes = Self.reminderChoices.contains(minutes) ? minutes : 0
    }

    @MainActor func setReminder(minutes: Int) async -> Bool {
        guard Self.reminderChoices.contains(minutes) else { return false }
        let id = UUID()
        requestID = id
        if minutes > 0 {
            let permission = await notificationPermission()
            guard requestID == id else { return false }
            switch permission {
            case .authorized:
                break
            case .notDetermined:
                guard await authorize(), requestID == id else { return false }
            case .denied:
                openNotificationSettings()
                return false
            }
        }
        reminderMinutes = minutes
        defaults.set(minutes, forKey: "reminderMinutes")
        reminderDidChange?()
        return true
    }
}

// One submission per crossing. A new deadline or lead time can arm a later reminder.
// Starting inside the selected interval never sends an immediate alert.
struct SessionReminder {
    enum Event: Equatable { case submit(UUID), withdraw(UUID) }
    private enum State: Equatable { case idle, armed, pending(UUID), accepted(UUID) }
    private var deadline: TimeInterval?
    private var lead = 0
    private var state = State.idle

    mutating func update(deadline: TimeInterval?, now: TimeInterval, minutes: Int) -> Event? {
        let target = deadline.flatMap { $0 > now && minutes > 0 ? $0 : nil }
        if self.deadline != target || minutes != lead {
            let previous = state
            self.deadline = target
            lead = minutes
            state = (target ?? now) - now > Double(minutes * 60) ? .armed : .idle
            if case .accepted(let id) = previous { return .withdraw(id) }
            return nil
        }
        guard state == .armed, let target, target - now <= Double(minutes * 60) else { return nil }
        let id = UUID()
        state = .pending(id)
        return .submit(id)
    }

    // macOS accepts a request before deciding how to present it.
    mutating func complete(_ id: UUID, accepted: Bool) -> Bool {
        guard state == .pending(id) else { return false }
        state = accepted ? .accepted(id) : .idle
        return true
    }

    func accepts(_ id: UUID, deadline: TimeInterval?, now: TimeInterval) -> Bool {
        state == .accepted(id) && self.deadline == deadline && (deadline ?? now) > now
    }
}
