import Foundation

/// Runs an import where a function that calls itself once for each step, or never ends, shows.
enum SmallStack {
    /// What a thread other than the main one gets, as on the iPad, which imports on a global queue.
    static let size = 512 << 10

    /// Written before the signal and read after it.
    private final class Box<T: Sendable>: @unchecked Sendable { var result: Result<T, any Error>? }

    /// What `body` gives on a thread with a stack of `bytes`, or nil when it hasn't ended in `seconds`. What
    /// it makes is let go of on that thread too, but for what it gives.
    static func run<T: Sendable>(
        bytes: Int = size, seconds: Double = 60, _ body: @escaping @Sendable () throws -> T
    ) -> Result<T, any Error>? {
        let box = Box<T>()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.result = Result { try body() }
            done.signal()
        }
        thread.stackSize = bytes
        thread.start()
        return done.wait(timeout: .now() + seconds) == .success ? box.result : nil
    }
}
