import Foundation

/// Numeric versions ordered by major, minor and patch.
struct AppVersion: Comparable {
    private let components: [Int]

    init?(_ rawValue: String) {
        var value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.first == "v" || value.first == "V" { value.removeFirst() }
        self.init(componentsOf: value, allowedCount: 1...3)
    }

    init?(releaseTag: String) {
        guard releaseTag.first == "v" else { return nil }
        self.init(releaseVersion: String(releaseTag.dropFirst()))
    }

    init?(releaseVersion: String) {
        self.init(componentsOf: releaseVersion, allowedCount: 3...3)
    }

    private init?(componentsOf value: String, allowedCount: ClosedRange<Int>) {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard allowedCount.contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }),
                  let number = Int(part) else { return nil }
            numbers.append(number)
        }
        components = numbers + Array(repeating: 0, count: 3 - numbers.count)
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.components.lexicographicallyPrecedes(rhs.components)
    }
}
