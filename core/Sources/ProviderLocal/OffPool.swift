import Dispatch

/// Runs a system call that keeps its thread for long (copying a whole file) on a thread of its own instead of on
/// the threads Swift's tasks share. Seen on Windows with two jobs copying four large files each: the copies went
/// on, but the job engine published no progress and a third job did not start until a file was done. A serial
/// queue of its own gets its own thread.
func offPool<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue(label: "dev.dualis.blocking", qos: .userInitiated).async {
            continuation.resume(with: Result(catching: work))
        }
    }
}
