import Foundation

// Used on the main thread. Each sample is bounded and runs off the UI thread.
final class GuardianStatusObserver {
    private let queue = DispatchQueue(label: "local.wakecup.guardian.status")
    private var identity: ProcessIdentity?
    private var bootID: String?
    private var heartbeat = GuardianHeartbeat()

    func isResponding(_ status: SessionStatus, at now: TimeInterval) -> Bool {
        guard let current = status.helperIdentity, current.pid == status.helperPID,
              processExists(current.pid), let sessionBoot = status.bootID else { return false }
        if let actual = processIdentity(current.pid), actual != current { return false }
        if identity != current || bootID != sessionBoot {
            guard sessionBoot == (try? systemBootID()) else { return false }
            identity = current
            bootID = sessionBoot
            heartbeat = GuardianHeartbeat()
        }
        if heartbeat.beginProbe(at: now) {
            queue.async {
                let reply = GuardianStatusSocket.probe(pid: current.pid)
                let receivedAt = continuousNow()
                DispatchQueue.main.async {
                    guard self.identity == current, self.bootID == sessionBoot else { return }
                    self.heartbeat.completeProbe(responsive: reply == .responsive, at: receivedAt)
                }
            }
        }
        return heartbeat.isResponding(status, at: now)
    }
}

// A delayed UI tick may launch a probe after the previous sample has expired.
// Only an outstanding probe gets grace. A failed reply cannot renew the lease.
struct GuardianHeartbeat {
    private var lastResponse: TimeInterval?
    private var nextProbe = 0.0
    private var probing = false
    private var waitingSince: TimeInterval?
    // The socket poll takes up to 1.5 s. Allow the next one-second UI tick to see its reply.
    private static let replyGrace: TimeInterval = 2

    mutating func beginProbe(at now: TimeInterval) -> Bool {
        guard !probing, now >= nextProbe else { return false }
        probing = true
        nextProbe = now + 4
        return true
    }

    mutating func completeProbe(responsive: Bool, at now: TimeInterval) {
        probing = false
        if responsive {
            lastResponse = now
            waitingSince = nil
        }
    }

    mutating func isResponding(_ status: SessionStatus, at now: TimeInterval) -> Bool {
        if status.hasRecentActivity(at: now, lastSocketResponse: lastResponse) {
            waitingSince = nil
            return true
        }
        // A completed probe may still be queued behind a delayed tick on the main thread.
        guard probing, now.isFinite else { return false }
        let since = waitingSince ?? now
        waitingSince = since
        return now >= since && now - since < Self.replyGrace
    }
}
