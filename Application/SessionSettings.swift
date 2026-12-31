import Foundation

struct SessionPowerSettings: Equatable {
    var allowBattery: Bool
    var threshold: Double
    var mode: PowerMode { allowBattery ? .battery : .ac }
}

// Only confirmed values reach preferences. Keep the existing keys across upgrades.
struct SessionOptions: Equatable {
    var closedLid: Bool
    var power: SessionPowerSettings

    init(defaults: UserDefaults) {
        closedLid = defaults.object(forKey: "closedLid") as? Bool ?? true
        let threshold = defaults.object(forKey: "threshold") as? Double ?? 20
        power = SessionPowerSettings(allowBattery: defaults.object(forKey: "allowBattery") as? Bool ?? true,
            threshold: min(Double(BatteryThreshold.range.upperBound), max(Double(BatteryThreshold.range.lowerBound), threshold)))
    }

    func save(to defaults: UserDefaults) {
        if defaults.object(forKey: "closedLid") as? Bool != closedLid { defaults.set(closedLid, forKey: "closedLid") }
        if defaults.object(forKey: "allowBattery") as? Bool != power.allowBattery { defaults.set(power.allowBattery, forKey: "allowBattery") }
        if defaults.object(forKey: "threshold") as? Double != power.threshold { defaults.set(power.threshold, forKey: "threshold") }
    }
}

enum ThermalStopConfirmation { case once, remember }

struct ThermalChange {
    let level: ThermalStopLevel
    let confirmation: ThermalStopConfirmation?
}

// The panel can keep edits while automation changes the running session.
struct SessionSettingsDraft {
    var display: DisplayMode?
    var power: SessionPowerSettings?
    var thermal: ThermalChange?
    var closedLid: Bool?
    var lidIsClosed: Bool?
    var time = EndTimeDraft()

    var hasChanges: Bool {
        time.dirty || display != nil || power != nil || closedLid != nil || thermal != nil
    }

    mutating func changePower(_ current: SessionPowerSettings, edit: (inout SessionPowerSettings) -> Void) {
        var changed = power ?? current
        edit(&changed)
        power = changed == current ? nil : changed
    }

    mutating func reconcilePower(previous: SessionPowerSettings, current: SessionPowerSettings, applied: Bool) {
        guard var edited = power else { return }
        if edited.allowBattery == previous.allowBattery { edited.allowBattery = current.allowBattery }
        if edited.threshold == previous.threshold { edited.threshold = current.threshold }
        power = applied || edited == current ? nil : edited
    }
}

struct EndTimeDraft {
    var choice: EndTimeSelection.Choice = .oneHour
    var dirty = false
    var invalid = false
    var unresolved: (day: Date, clockTime: EndTimeSelection.ClockTime)?

    private static let preferenceKey = "endTimeChoice"

    static func saved(in defaults: UserDefaults, now: Date) -> Self {
        guard let data = defaults.data(forKey: preferenceKey),
              let choice = try? JSONDecoder().decode(EndTimeSelection.Choice.self, from: data),
              validForStorage(choice, now: now) else { return Self() }
        return Self(choice: choice)
    }

    static func save(_ choice: EndTimeSelection.Choice, to defaults: UserDefaults, now: Date) {
        guard validForStorage(choice, now: now), let data = try? JSONEncoder().encode(choice.forStorage) else { return }
        defaults.set(data, forKey: preferenceKey)
    }

    private static func validForStorage(_ choice: EndTimeSelection.Choice, now: Date) -> Bool {
        guard let date = choice.date(from: now) else { return true }
        return EndTimeSelection.issue(for: date, from: now) == nil
    }

    func editDay(_ day: Date, selectedDate: Date?, now: Date, calendar: Calendar) -> EndTimeSelection.ClockEdit {
        var seed = selectedDate ?? now.addingTimeInterval(3600)
        if selectedDate == nil, calendar.isDate(day, inSameDayAs: now),
           let today = calendar.dateInterval(of: .day, for: now), seed >= today.end {
            seed = today.end.addingTimeInterval(-60)
        }
        let clock = unresolved?.clockTime ?? EndTimeSelection.ClockTime(seed, calendar: calendar)
        guard let date = clock.date(on: day, calendar: calendar, from: now) else { return .nonexistent(clock, on: day) }
        return .resolved(date)
    }

    mutating func clearError() {
        unresolved = nil
        invalid = false
    }

    mutating func select(_ value: EndTimeSelection.Choice, active: Bool, endDate: Date?) {
        clearError()
        dirty = active && !matchesApplied(value, endDate: endDate)
        if !active || dirty { choice = value }
    }

    mutating func reconcile(_ applied: EndTimeSelection.Choice, endDate: Date?, appliesDraft: Bool) {
        guard dirty && !appliesDraft else {
            self = Self(choice: applied)
            return
        }
        // Automation changed the timer. Keep typed times fixed, and extensions relative.
        guard !invalid, case .preset(let preset, _) = choice else { return }
        if let endDate, let amount = preset.duration {
            choice = .preset(preset, date: endDate.addingTimeInterval(amount))
        } else if endDate == nil {
            self = Self(choice: applied)
        }
    }

    mutating func setInvalid(_ value: Bool, active: Bool, endDate: Date?) {
        invalid = value || unresolved != nil
        if invalid && active && !dirty {
            choice = endDate.map(EndTimeSelection.Choice.date) ?? .preset(.indefinitely, date: nil)
            dirty = true
        }
    }

    func issue(active: Bool, now: Date) -> EndTimeSelection.Issue? {
        if unresolved != nil { return .nonexistentTime }
        if invalid { return .incomplete }
        if active && !dirty { return nil }
        return choice.date(from: now).flatMap { EndTimeSelection.issue(for: $0, from: now) }
    }

    func duration(from now: Date) throws -> TimeInterval? {
        if unresolved != nil { throw EndTimeSelection.Issue.nonexistentTime }
        guard !invalid else { throw EndTimeSelection.Issue.incomplete }
        return try choice.validatedDuration(from: now)
    }

    private func matchesApplied(_ value: EndTimeSelection.Choice, endDate: Date?) -> Bool {
        switch value {
        case .date(let date):
            guard let endDate else { return false }
            // The editor displays minutes. Reselecting the same minute preserves seconds.
            return date == endDate || date == Calendar.current.dateInterval(of: .minute, for: endDate)?.start
        case .preset(.indefinitely, _): return endDate == nil
        case .preset, .duration: return false
        }
    }
}
