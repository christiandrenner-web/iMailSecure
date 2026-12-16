import Foundation

enum AsyncTimeoutError: LocalizedError {
    case timedOut(seconds: Int)
    var errorDescription: String? {
        switch self {
        case .timedOut(let s):
            return "Zeitüberschreitung nach \(s) Sekunden. Bitte Verbindung/Server prüfen."
        }
    }
}

func withTimeout<T>(seconds: Int, operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask {
            try await operation()
        }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
            throw AsyncTimeoutError.timedOut(seconds: seconds)
        }
        let result = try await group.next()!
        group.cancelAll()
        return result
    }
}
