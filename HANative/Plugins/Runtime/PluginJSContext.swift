import Foundation
import JavaScriptCore

/// What the JS side sends out, delivered on the main thread in order. Arguments are already type- and size-checked.
@MainActor
protocol PluginHostSink: AnyObject {
    func jsCommit(rootID: Int, ops: String)
    func jsRequest(rootID: Int, requestID: Int, kind: String, payload: String)
    func jsSetTimeout(timerID: Int, ms: Double)
    func jsClearTimeout(timerID: Int)
    func jsLog(level: String, message: String)
}

/// One plugin's JavaScriptCore VM + context (all of that plugin's card roots live in it). Only used on the JS thread.
///
/// The only native object JS can reach is `__host` (five functions, frozen, non-writable, non-configurable) –
/// no `JSExport` objects, no Swift objects in `JSValue`s. Every argument is checked here before it leaves JS.
final class PluginJSContext: @unchecked Sendable {
    enum LoadError: Error, Equatable {
        case protocolMismatch(Int)
        case exception(String)
        case notDefined
    }

    let owner: String
    private let vm: JSVirtualMachine
    private let context: JSContext
    private var api: JSValue?
    private var lastException: String?
    private let limits = PrimitiveSchema.bundled.limits
    /// Not a strong ref: the session owns the context.
    private weak var sink: (any PluginHostSink)?

    /// Must run on the JS thread.
    init(owner: String, sink: any PluginHostSink) {
        self.owner = owner
        self.sink = sink
        vm = JSVirtualMachine()
        context = JSContext(virtualMachine: vm)
        context.name = "plugin \(owner)"
        context.exceptionHandler = { [weak self] _, e in self?.lastException = e?.toString() ?? "exception" }
        installHost()
    }

    private func installHost() {
        let maxBatch = limits.maxBatchBytes, maxReq = limits.maxRequestBytes
        let send: (@escaping @MainActor (any PluginHostSink) -> Void) -> Void = { [weak self] f in
            guard let self else { return }
            let s = self.sink
            DispatchQueue.main.async { MainActor.assumeIsolated { if let s { f(s) } } }
        }
        func int(_ v: JSValue?) -> Int? {
            guard let v, v.isNumber else { return nil }
            let d = v.toDouble()
            return d.isFinite && d.rounded() == d && d >= 0 && d < 1e9 ? Int(d) : nil
        }
        func str(_ v: JSValue?, max: Int) -> String? {
            guard let v, v.isString, let s = v.toString(), s.utf8.count <= max else { return nil }
            return s
        }
        let commit: @convention(block) (JSValue?, JSValue?) -> Void = { r, o in
            guard let root = int(r), let ops = str(o, max: maxBatch) else { return }
            send { $0.jsCommit(rootID: root, ops: ops) }
        }
        let request: @convention(block) (JSValue?, JSValue?, JSValue?, JSValue?) -> Void = { r, i, k, p in
            guard let root = int(r), let id = int(i), let kind = str(k, max: 32), let payload = str(p, max: maxReq) else { return }
            send { $0.jsRequest(rootID: root, requestID: id, kind: kind, payload: payload) }
        }
        let setTimeout: @convention(block) (JSValue?, JSValue?) -> Void = { i, m in
            guard let id = int(i), let ms = m.flatMap({ $0.isNumber ? $0.toDouble() : nil }), ms.isFinite else { return }
            send { $0.jsSetTimeout(timerID: id, ms: min(max(ms, 0), 86_400_000)) }
        }
        let clearTimeout: @convention(block) (JSValue?) -> Void = { i in
            guard let id = int(i) else { return }
            send { $0.jsClearTimeout(timerID: id) }
        }
        let log: @convention(block) (JSValue?, JSValue?) -> Void = { l, m in
            guard let level = str(l, max: 16), let msg = m.flatMap({ $0.isString ? $0.toString() : nil }) else { return }
            send { $0.jsLog(level: level, message: String(msg.prefix(1000))) }
        }
        let host = JSValue(newObjectIn: context)!
        host.setObject(commit, forKeyedSubscript: "commit" as NSString)
        host.setObject(request, forKeyedSubscript: "request" as NSString)
        host.setObject(setTimeout, forKeyedSubscript: "setTimeout" as NSString)
        host.setObject(clearTimeout, forKeyedSubscript: "clearTimeout" as NSString)
        host.setObject(log, forKeyedSubscript: "log" as NSString)
        context.setObject(host, forKeyedSubscript: "__hostInit" as NSString)
        context.evaluateScript("""
            (function () {
              var h = globalThis.__hostInit;
              delete globalThis.__hostInit;
              Object.freeze(h);
              Object.defineProperty(globalThis, "__host", { value: h, writable: false, configurable: false, enumerable: false });
            })();
            """)
        #if DEBUG
        // HA_NOW pins the native clock (Date.current) for stories; the plugin's clock (useNow, useHistory's
        // `hours` window) must agree with the host's answers, so it gets the same instant.
        if let pinned = Date.pinnedNow {
            // `new Date()` too (most plugins read the clock that way); `new Date(x)` and `Date(…)` are unchanged.
            context.evaluateScript("""
            (function () {
              const t = \(Int64(pinned.timeIntervalSince1970 * 1000)), D = Date;
              function P(...a) { return new.target ? (a.length ? new D(...a) : new D(t)) : D(); }
              Object.setPrototypeOf(P, D); P.prototype = D.prototype; P.now = () => t;
              Object.defineProperty(D.prototype, "constructor", { value: P });
              globalThis.Date = P;
            })();
            """)
        }
        #endif
    }

    /// Evaluates the runtime prelude and the plugin bundle; checks the protocol and that the plugin defined itself.
    func load(prelude: String, bundle: String, expectedProtocol: Int) throws {
        lastException = nil
        context.evaluateScript(prelude, withSourceURL: URL(string: "homatic://runtime/homatic-runtime.js"))
        if let e = lastException { throw LoadError.exception(e) }
        api = context.objectForKeyedSubscript("__homatic")
        let proto = Int(api?.objectForKeyedSubscript("protocol").toInt32() ?? -1)
        guard proto == expectedProtocol else { throw LoadError.protocolMismatch(proto) }
        context.evaluateScript(bundle, withSourceURL: URL(string: "homatic://plugin/\(owner)/plugin.bundle.js"))
        if let e = lastException { throw LoadError.exception(e) }
        guard api?.invokeMethod("isDefined", withArguments: []).toBool() == true else { throw LoadError.notDefined }
    }

    /// `__homatic.<method>(...args)`; returns the exception text, if any.
    @discardableResult
    func call(_ method: String, _ args: [Any]) -> String? {
        lastException = nil
        let r = api?.invokeMethod(method, withArguments: args)
        if let e = lastException { return e }
        return r == nil ? "runtime not loaded" : nil
    }

    func string(_ method: String) -> String? {
        api?.invokeMethod(method, withArguments: [])?.toString()
    }

    /// Plugin code (tests): evaluates `script` in the plugin's global scope.
    func evaluate(_ script: String) -> JSValue? {
        lastException = nil
        return context.evaluateScript(script)
    }

    var exception: String? { lastException }
}
