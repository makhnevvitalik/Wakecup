import Foundation

extension RemainingTimeFormat {
    func title(seconds: Int?, locale: Locale = .autoupdatingCurrent) -> String {
        guard let seconds else { return "∞" }
        let minutes = max(1, (seconds + 59) / 60)
        if self == .full {
            // Format elapsed hours, including durations longer than a day, as a duration.
            return Duration.seconds(minutes * 60).formatted(.time(pattern: .hourMinute).locale(locale))
        }
        return seconds >= 3600 ? localizedFormat("%dh", (seconds + 3599) / 3600) : localizedFormat("%dm", minutes)
    }
}
