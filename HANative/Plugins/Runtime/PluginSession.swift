import Foundation
import JavaScriptCore
import Observation

/// One plugin's running context on one HA server: its JS context (on the shared JS thread), card roots, timers,
/// storage, and every request the plugin makes – each checked against the calling root's capabilities.
@Observable
@MainActor
final class PluginSession: PluginHostSink {
    enum State: Equatable {
        case loading
        case ready
        case failed(String)
    }

    let plugin: InstalledPlugin
    let manifest: PluginManifest
    let owner: String
    private(set) var state: State = .loading
    @ObservationIgnored private(set) var roots: [Int: PluginRoot] = [:]
    @ObservationIgnored private var js: PluginJSContext?
    @ObservationIgnored private var timers: [Int: DispatchWorkItem] = [:]
    @ObservationIgnored let storage: PluginStorage
    /// Weak: the shared runtime can outlive the store (and its host) while a request is still in flight.
    @ObservationIgnored weak var host: PluginHost?
    @ObservationIgnored private var nextRoot = 1
    @ObservationIgnored private var idleTeardown: DispatchWorkItem?
    @ObservationIgnored private let limits = PrimitiveSchema.bundled.limits
    @ObservationIgnored private var logBudget = (count: 0, window: Date())

    init(plugin: InstalledPlugin, manifest: PluginManifest, host: PluginHost, storageDirectory: URL) {
        self.plugin = plugin
        self.manifest = manifest
        self.host = host
        owner = "\(plugin.id)@\(plugin.version)#\(UUID().uuidString.prefix(8))"
        storage = PluginStorage(directory: storageDirectory, cap: manifest.storageCap)
    }

    /// Creates the context and evaluates prelude + bundle on the JS thread. `bundle` was sha-checked by the host.
    func start(prelude: String, bundle: String) {
        let owner = owner
        let state = PluginRuntime.signposter.beginInterval("context load", id: PluginRuntime.signposter.makeSignpostID())
        PluginRuntime.shared.enqueue(owner: owner) { [weak self] in
            guard let self else { return }
            let ctx = PluginJSContext(owner: owner, sink: self)
            var failure: String?
            do { try ctx.load(prelude: prelude, bundle: bundle, expectedProtocol: PrimitiveSchema.bundled.protocolVersion) }
            catch { failure = String(describing: error) }
            PluginRuntime.signposter.endInterval("context load", state)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let failure { self.fail("load: \(failure)") } else { self.js = ctx; self.state = .ready; self.roots.values.forEach { $0.didLoad() } }
                }
            }
        }
    }

    func fail(_ reason: String) {
        PluginRuntime.log.error("plugin \(self.plugin.id, privacy: .public) failed: \(reason, privacy: .public)")
        state = .failed(reason)
        roots.values.forEach { $0.sessionFailed() }
        dropContext()
    }

    // MARK: - Roots

    func makeRoot(config: JSON, cache: PluginTreeCache?, mountEntity: String? = nil) -> PluginRoot {
        idleTeardown?.cancel()
        let id = nextRoot
        nextRoot += 1
        let r = PluginRoot(id: id, session: self, config: config, cache: cache, mountEntity: mountEntity)
        roots[id] = r
        return r
    }

    func remove(_ root: PluginRoot) {
        guard roots.removeValue(forKey: root.id) != nil else { return }
        call("unmount", [root.id])
        if roots.isEmpty { scheduleIdleTeardown() }
    }

    /// No cards for 60 s: the context goes (memory scales with plugins on screen).
    private func scheduleIdleTeardown() {
        idleTeardown?.cancel()
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { if let self, self.roots.isEmpty { self.host?.endSession(self) } }
        }
        idleTeardown = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: w)
    }

    func dropContext() {
        timers.values.forEach { $0.cancel() }
        timers = [:]
        if let ctx = js {
            js = nil
            // released on the JS thread, where it was used
            PluginRuntime.shared.enqueue(owner: owner) { _ = ctx }
        }
    }

    /// Calls `__homatic.<method>` on the JS thread. Exceptions fail the root (or the plugin, without a root).
    func call(_ method: String, _ args: [Any], root: Int? = nil) {
        guard let ctx = js else { return }
        PluginRuntime.shared.enqueue(owner: owner) { [weak self] in
            guard let e = ctx.call(method, args) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let root, let r = self?.roots[root] { r.fail("exception: \(e)") } else { self?.fail("exception in \(method): \(e)") }
                }
            }
        }
    }

    var isLoaded: Bool { js != nil }

    #if DEBUG
    /// Tests: runs `script` in the plugin's context and returns its string result.
    func evaluateForTests(_ script: String) async -> String? {
        guard let ctx = js else { return nil }
        return await withCheckedContinuation { c in
            PluginRuntime.shared.enqueue(owner: owner) { c.resume(returning: ctx.evaluate(script)?.toString()) }
        }
    }

    func statsForTests() async -> JSON? {
        guard let ctx = js else { return nil }
        return await withCheckedContinuation { c in
            PluginRuntime.shared.enqueue(owner: owner) { c.resume(returning: ctx.string("stats").flatMap { try? JSON.from(data: Data($0.utf8)) }) }
        }
    }

    var timerCount: Int { timers.count }
    #endif

    // MARK: - From JS (main thread, args checked)

    func jsCommit(rootID: Int, ops: String) {
        guard let r = roots[rootID] else { return } // not this context's root: ignored
        r.commit(ops)
    }

    /// Requests being answered right now, across every session (screenshot stories wait until it's 0).
    static var inFlight = 0

    func jsRequest(rootID: Int, requestID: Int, kind: String, payload: String) {
        guard let r = roots[rootID] else {
            if requestID > 0 { resolve(requestID, .failure(.denied("foreign root"))) }
            return
        }
        guard let p = try? JSON.from(data: Data(payload.utf8)) else { resolve(requestID, .failure(.invalid("payload"))); return }
        if kind == "error" { r.fail(PluginText.sanitize(p["message"]?.string ?? "error", max: 300)); return }
        guard r.allowRequest() else { resolve(requestID, .failure(.limit("rate"))); return }
        Self.inFlight += 1
        Task { @MainActor in
            let result = await r.handle(kind: kind, payload: p)
            resolve(requestID, result)
            Self.inFlight -= 1
        }
    }

    func resolve(_ id: Int, _ r: Result<JSON, PluginError>) {
        guard id > 0 else { return }
        switch r {
        case .success(let v):
            call("resolve", [id, true, (try? String(data: v.data(), encoding: .utf8)) ?? "null"])
        case .failure(let e):
            PluginRuntime.log.debug("plugin \(self.plugin.id, privacy: .public) request denied: \(e.detail, privacy: .public)")
            call("resolve", [id, false, "{\"code\":\"\(e.code)\"}"])
        }
    }

    func jsSetTimeout(timerID: Int, ms: Double) {
        guard timers.count < limits.maxTimers || timers[timerID] != nil else { return }
        timers[timerID]?.cancel()
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.timers.removeValue(forKey: timerID) != nil else { return }
                self.call("fire", [timerID])
            }
        }
        timers[timerID] = w
        DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000, execute: w)
    }

    func jsClearTimeout(timerID: Int) {
        timers.removeValue(forKey: timerID)?.cancel()
    }

    /// console → os_log, private, rate-limited (20 lines / 10 s); debug verbosity only in DEBUG builds.
    func jsLog(level: String, message: String) {
        let now = Date()
        if now.timeIntervalSince(logBudget.window) > 10 { logBudget = (0, now) }
        logBudget.count += 1
        guard logBudget.count <= 20 else { return }
        #if DEBUG
        PluginRuntime.log.log(level: level == "error" ? .error : .debug, "[\(self.plugin.id, privacy: .public)] \(message, privacy: .private)")
        #else
        if level == "error" { PluginRuntime.log.error("[\(self.plugin.id, privacy: .public)] \(message, privacy: .private)") }
        #endif
    }
}
