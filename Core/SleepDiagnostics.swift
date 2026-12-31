// A global sleep flag has no reliable owner, so report it separately.
struct SleepDiagnostics: Sendable {
    let sleepDisabled: Bool?
    let blockers: Blockers?

    struct Blockers: Sendable {
        let wakecup: Bool
        let others: [String]
    }
}
