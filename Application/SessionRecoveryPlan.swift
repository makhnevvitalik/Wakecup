import Foundation

// Classify a previous session before deciding whether authorization is needed.
// Only the model changes the current session or starts a privileged operation.
struct SessionRecoveryPlan {
    let files: SessionFiles
    let configuration: SessionConfiguration
    let status: SessionStatus?

    enum Startup { case unreadable, preparing, discard, ignore, stopGuardian, interrupted }
    enum Retry { case confirmStartup, stopGuardian, authorize }

    init?(defaults: UserDefaults, operations: SessionOperations) {
        guard let path = defaults.string(forKey: "lastSession"),
              let files = try? SessionFiles(url: URL(fileURLWithPath: path)),
              let config = try? files.read("configuration.json", as: SessionConfiguration.self),
              config.closedLid else { return nil }
        self.files = files
        configuration = config
        status = try? operations.readGuardianStatus(files)
    }

    func startup(using operations: SessionOperations) -> Startup {
        guard let status, status.phase != .unknown else { return .unreadable }
        if status.phase == .preparing { return .preparing }
        if status.sleepRestored { return .discard }
        guard status.ownsSleepChange else { return .ignore }
        return operations.guardianResponding(status, operations.now()) ? .stopGuardian : .interrupted
    }

    static func retry(_ files: SessionFiles, using operations: SessionOperations) -> Retry {
        guard let status = try? operations.readGuardianStatus(files), status.phase != .preparing,
              status.phase != .unknown || !status.sleepRestored else { return .confirmStartup }
        if status.phase.expectsHeartbeat, operations.guardianResponding(status, operations.now()) {
            return .stopGuardian
        }
        return .authorize
    }

    enum Progress { case waiting, finished(SessionStatus), timedOut }

    static func progress(_ files: SessionFiles, using operations: SessionOperations, elapsed: TimeInterval,
                         stopping: Bool) -> Progress {
        if let status = try? operations.readGuardianStatus(files),
           status.phase.isTerminal, status.sleepRestored || stopping {
            return .finished(status)
        }
        return elapsed >= 30 ? .timedOut : .waiting
    }
}
