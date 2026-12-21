import Foundation

/// A dedicated thread that runs JavaScript jobs one at a time, in order. Every plugin context is only ever touched
/// from the current `JSThread` (one at a time), so contexts need no locking of their own.
final class JSThread: @unchecked Sendable {
    struct Job {
        let owner: String
        let run: () -> Void
    }

    private let cond = NSCondition()
    private var queue: [Job] = []
    private var running: (owner: String, started: UInt64)?
    private var abandoned = false
    private(set) var thread: Thread!
    let name: String

    init(name: String) {
        self.name = name
        let t = Thread { [unowned self] in self.loop() }
        t.name = name
        t.qualityOfService = .userInitiated
        t.stackSize = 8 << 20
        thread = t
        t.start()
    }

    func enqueue(_ job: Job) {
        cond.lock()
        if !abandoned { queue.append(job); cond.signal() }
        cond.unlock()
    }

    /// The job running now: owner and milliseconds since it started.
    func runningJob() -> (owner: String, ms: Double)? {
        cond.lock(); defer { cond.unlock() }
        guard let r = running else { return nil }
        return (r.owner, Double(DispatchTime.now().uptimeNanoseconds - r.started) / 1e6)
    }

    /// Nothing running and nothing queued.
    var isIdle: Bool {
        cond.lock(); defer { cond.unlock() }
        return running == nil && queue.isEmpty
    }

    var isCurrent: Bool { Thread.current === thread }

    /// Gives up on this thread (its job is stuck): it never runs another job. Returns the jobs still queued.
    func abandon() -> [Job] {
        cond.lock(); defer { cond.unlock() }
        abandoned = true
        let rest = queue
        queue = []
        cond.signal()
        return rest
    }

    private func loop() {
        while true {
            cond.lock()
            while queue.isEmpty && !abandoned { cond.wait() }
            if abandoned { cond.unlock(); return }
            let job = queue.removeFirst()
            running = (job.owner, DispatchTime.now().uptimeNanoseconds)
            cond.unlock()
            autoreleasepool { job.run() }
            cond.lock()
            running = nil
            let stop = abandoned
            cond.unlock()
            if stop { return }
        }
    }
}
