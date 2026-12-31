import Foundation
import IOKit.pwr_mgt

enum SleepDiagnosticsReader {
    static func read() async -> SleepDiagnostics {
        await Task.detached(priority: .userInitiated) {
            SleepDiagnostics(sleepDisabled: try? readDisabled(), blockers: readBlockers())
        }.value
    }

    private static func readBlockers() -> SleepDiagnostics.Blockers? {
        var result: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&result) == kIOReturnSuccess,
              let rows = result?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return nil }
        return classify(rows, currentPID: getpid()) { pid in
            var buffer = [CChar](repeating: 0, count: 1024)
            guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return "PID \(pid)" }
            return String(cString: buffer)
        }
    }

    static func classify(_ rows: [NSNumber: [[String: Any]]], currentPID: Int32,
                         name: (Int32) -> String) -> SleepDiagnostics.Blockers {
        let types: Set<String> = [kIOPMAssertionTypePreventUserIdleSystemSleep,
                                  kIOPMAssertionTypePreventSystemSleep, kIOPMAssertionTypeNoIdleSleep]
        var own = false
        var others = Set<String>()
        for (number, assertions) in rows {
            guard assertions.contains(where: {
                guard let type = $0[kIOPMAssertionTypeKey] as? String, types.contains(type),
                      let level = $0[kIOPMAssertionLevelKey] as? NSNumber else { return false }
                return level.intValue != 0
            }) else { continue }
            if number.int32Value == currentPID { own = true }
            else { others.insert(name(number.int32Value)) }
        }
        return SleepDiagnostics.Blockers(wakecup: own, others: others.sorted())
    }
}
