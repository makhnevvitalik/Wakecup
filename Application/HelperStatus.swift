struct HelperStatus: Equatable {
    enum State: String { case missing, ready, updateRequired, unavailable }

    let state: State
    let selected: Bool
    let working: Bool
    let checking: Bool
    let detail: String
    let installationError: String?
    let updateRequired: Bool

    var installed: Bool { state.installed }
    var usesHelper: Bool { state.usesHelper(selected: selected) }
}

extension HelperStatus.State {
    var installed: Bool { self != .missing }
    func usesHelper(selected: Bool) -> Bool { selected && self == .ready }
}
