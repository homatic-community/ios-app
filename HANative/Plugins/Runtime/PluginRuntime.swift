import Foundation
import OSLog

/// The app-wide JS executor: one shared JS thread for every plugin context, plus the watchdog.
///
/// Watchdog: a job running longer than `watchdogMs` (250 ms) means the plugin hung (public JSC can't interrupt
/// it). Its owner is disabled, the stuck thread is abandoned (leaked, it never runs another job) and the other
/// plugins' queued jobs move to a fresh thread. After `maxAbandonedThreads` abandoned threads in a session every
/// plugin stays off until the app is relaunched.
final class PluginRuntime: @unchecked Sendable {
    static let shared = PluginRuntime()

    static let log = Logger(subsystem: AppLog.subsystem, category: "plugins")
    static let signposter = OSSignposter(subsystem: AppLog.subsystem, category: "plugins")

    let maxAbandonedThreads = 3
    private let lock = NSLock()
    private var thread: JSThread
    private var generation = 1
    private var hung: Set<String> = []
    private(set) var abandonedThreads = 0
    private var timer: DispatchSourceTimer?
    /// Watchdog limit; tests lower it.
    var watchdogMs: Double = Double(PrimitiveSchema.bundled.limits.watchdogMs)
    /// Main-actor callbacks: an owner hung; all plugins are off for this session.
    var onHung: [(String) -> Void] = []

    init() {
        thread = JSThread(name: "homatic.js.1")
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "homatic.js.watchdog", qos: .userInitiated))
        t.schedule(deadline: .now() + 0.05, repeating: 0.05, leeway: .milliseconds(10))
        t.setEventHandler { [weak self] in self?.check() }
        t.resume()
        timer = t
    }

    var allDisabled: Bool { lock.withLock { abandonedThreads >= maxAbandonedThreads } }

    func isHung(_ owner: String) -> Bool { lock.withLock { hung.contains(owner) } }

    /// The JS thread has nothing to do (screenshot stories wait for it).
    var isIdle: Bool { lock.withLock { thread }.isIdle }

    /// Runs `job` on the JS thread after the jobs queued before it. Dropped if `owner` hung.
    func enqueue(owner: String, _ job: @escaping () -> Void) {
        let t: JSThread? = lock.withLock { hung.contains(owner) || abandonedThreads >= maxAbandonedThreads ? nil : thread }
        t?.enqueue(.init(owner: owner, run: job))
    }

    /// Runs `job` on the JS thread and waits for its result (tests, context creation).
    func sync<T>(owner: String, timeout: TimeInterval = 5, _ job: @escaping () -> T) -> T? {
        let done = DispatchSemaphore(value: 0)
        var result: T?
        enqueue(owner: owner) { result = job(); done.signal() }
        return done.wait(timeout: .now() + timeout) == .success ? result : nil
    }

    private func check() {
        let current = lock.withLock { thread }
        guard let r = current.runningJob(), r.ms > watchdogMs else { return }
        var notify: [(String) -> Void] = []
        lock.withLock {
            guard thread === current else { return }
            hung.insert(r.owner)
            abandonedThreads += 1
            generation += 1
            let rest = current.abandon().filter { $0.owner != r.owner }
            thread = JSThread(name: "homatic.js.\(generation)")
            rest.forEach(thread.enqueue)
            notify = onHung
        }
        Self.log.error("plugin \(r.owner, privacy: .public) blocked the JS thread for \(Int(r.ms)) ms: disabled (\(self.abandonedThreads) abandoned thread(s))")
        DispatchQueue.main.async { notify.forEach { $0(r.owner) } }
    }

    #if DEBUG
    /// Tests: forget hung owners and abandoned threads.
    func resetForTests() {
        lock.withLock {
            hung = []
            abandonedThreads = 0
        }
    }
    #endif
}
