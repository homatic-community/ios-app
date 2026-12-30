import Foundation
import JavaScriptCore

/// custom:button-card JavaScript templates (`[[[ … ]]]`), only for cards that have them: one JavaScriptCore context
/// for all of them, created on first use, on the plugins' JS thread under their watchdog (owner `button-card`:
/// a template that hangs turns them off for the session and the cards fall back to their static config).
///
/// The context reaches nothing native: the config, the entity states it reads and the user go in as JSON text,
/// the resolved config comes back as JSON text. Templates see `states`, `entity`, `user`, `hass` (`states`, `user`),
/// `variables` and `html`, like button-card. Actions only resolve `navigation_path`; services, data and targets
/// stay as written. Nested cards in `custom_fields` resolve themselves.
@MainActor
enum ButtonCardJS {
    static let owner = "button-card"

    struct Result: Equatable {
        let config: JSON
        /// Entities the templates read (or tried to): a change there re-runs them.
        let deps: Set<String>
    }

    /// Whether the card (not its nested `custom_fields` cards) has a template.
    static func hasTemplates(_ config: JSON) -> Bool {
        func walk(_ j: JSON, _ key: String?) -> Bool {
            switch j {
            case .string(let s): return isTemplate(s)
            case .array(let a): return a.contains { walk($0, nil) }
            case .object(let o):
                return o.contains { k, v in
                    if key == "custom_fields", v["card"] != nil { return false }
                    if k.hasSuffix("_action") { return v["navigation_path"]?.string.map(isTemplate) ?? false }
                    return walk(v, k)
                }
            default: return false
            }
        }
        return walk(config, nil)
    }

    nonisolated static func isTemplate(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("[[[") && t.hasSuffix("]]]")
    }

    /// The config with its templates replaced (a failing one becomes null). nil: JS is off (hung) or timed out.
    static func resolve(_ config: JSON, store: HAStore) async -> Result? {
        guard !PluginRuntime.shared.isHung(owner), !PluginRuntime.shared.allDisabled,
              let cfg = try? String(decoding: config.data(), as: UTF8.self) else { return nil }
        let user: JSON = ["name": .string(store.userName), "is_admin": .bool(store.isAdmin),
                          "id": store.userID.map(JSON.string) ?? .null]
        let userText = (try? String(decoding: user.data(), as: UTF8.self)) ?? "{}"
        var known: [String: JSON] = [:]
        var ids = literalEntityIDs(config)
        var read: Set<String> = []
        // A template building an entity id at runtime reads one we didn't send: send it and run again.
        for _ in 0..<3 {
            for id in ids where known[id] == nil { known[id] = store.existingEntity(id).map(stateJSON) ?? .null }
            let snapshot = JSON.object(known.filter { !$0.value.isNull })
            guard let snap = try? String(decoding: snapshot.data(), as: UTF8.self),
                  let out = await run(cfg, snap, userText) else { return nil }
            read.formUnion(out.read)
            let missing = Set(out.read.filter { $0.contains(".") }).subtracting(known.keys)
            if missing.isEmpty { return Result(config: out.config, deps: read) }
            ids = missing
        }
        return nil
    }

    /// `entity_id`-looking string literals in the config (incl. inside templates) and `triggers_update`.
    static func literalEntityIDs(_ config: JSON) -> Set<String> {
        var out: Set<String> = []
        let re = /\b([a-z_]+\.[a-z0-9_]+)\b/
        func walk(_ j: JSON) {
            switch j {
            case .string(let s): for m in s.matches(of: re) { out.insert(String(m.1)) }
            case .array(let a): a.forEach(walk)
            case .object(let o): o.values.forEach(walk)
            default: break
            }
        }
        walk(config)
        return out.filter { $0.split(separator: ".").first.map { !$0.isEmpty && !$0.hasPrefix("_") } ?? false }
    }

    /// An entity as HA's frontend has it in `hass.states`.
    static func stateJSON(_ e: EntityModel) -> JSON {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return ["entity_id": .string(e.id), "state": .string(e.state), "attributes": .object(e.attributes),
                "last_changed": .string(iso.string(from: e.lastChanged)),
                "last_updated": .string(iso.string(from: e.lastUpdated)), "context": [:]]
    }

    private struct Output: Sendable {
        let config: JSON
        let read: [String]
    }

    /// One job on the JS thread; nil after a second (the watchdog stops a hung template much earlier).
    private static func run(_ cfg: String, _ snap: String, _ user: String) async -> Output? {
        await withCheckedContinuation { (cont: CheckedContinuation<Output?, Never>) in
            let once = ResumeOnce(cont)
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { once.resume(nil) }
            PluginRuntime.shared.enqueue(owner: owner) {
                once.resume(ButtonCardJSContext.shared.evaluate(cfg, snap, user).flatMap { text in
                    guard let j = try? JSON.from(data: Data(text.utf8)), let c = j["config"] else { return nil }
                    return Output(config: c, read: j["read"]?.array?.compactMap(\.string) ?? [])
                })
            }
        }
    }
}

private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T, Never>?
    init(_ c: CheckedContinuation<T, Never>) { cont = c }
    func resume(_ v: T) {
        let c = lock.withLock { () -> CheckedContinuation<T, Never>? in defer { cont = nil }; return cont }
        c?.resume(returning: v)
    }
}

/// The JavaScriptCore side; only touched on the JS thread.
final class ButtonCardJSContext: @unchecked Sendable {
    static let shared = ButtonCardJSContext()
    /// Bigger results are dropped (the card keeps its static config).
    static let maxResultBytes = 512 * 1024

    private var context: JSContext?
    private var entry: JSValue?

    func evaluate(_ cfg: String, _ snap: String, _ user: String) -> String? {
        if context == nil {
            let c = JSContext(virtualMachine: JSVirtualMachine())!
            c.name = "button-card"
            c.evaluateScript(Self.bootstrap)
            context = c
            entry = c.objectForKeyedSubscript("__bc")
        }
        guard let r = entry?.call(withArguments: [cfg, snap, user]), r.isString, let s = r.toString(),
              s.utf8.count <= Self.maxResultBytes else { return nil }
        return s
    }

    /// Evaluates every template of one card: `variables` (lazily, each can read the others), then `entity`, then
    /// the rest with `entity` set. `states` records what's read, so the app can send missing entities and re-run.
    static let bootstrap = #"""
    (() => {
      const isT = v => typeof v === 'string' && /^\s*\[\[\[[\s\S]*\]\]\]\s*$/.test(v);
      const body = v => v.trim().slice(3, -3);
      const html = (s, ...v) => Array.isArray(s) ? s.reduce((a, x, i) => a + x + (i < v.length ? String(v[i]) : ''), '') : String(s);
      Object.defineProperty(globalThis, '__bc', { value: (cfgText, snapText, userText) => {
        const cfg = JSON.parse(cfgText), snap = JSON.parse(snapText), user = JSON.parse(userText);
        const read = new Set();
        const states = new Proxy({}, {
          get: (_, k) => { if (typeof k !== 'string') return undefined; read.add(k); return snap[k]; },
          has: (_, k) => k in snap,
          ownKeys: () => Reflect.ownKeys(snap),
          getOwnPropertyDescriptor: (_, k) => k in snap ? { value: snap[k], enumerable: true, configurable: true } : undefined,
        });
        const hass = { states, user };
        const run = (code, entity, variables) => {
          try { return new Function('states', 'entity', 'user', 'hass', 'variables', 'html', body(code))(states, entity, user, hass, variables, html); }
          catch (e) { return null; }
        };
        // Each variable evaluates on first read, so one may use another whatever order the keys arrive in.
        const evalVars = entity => {
          const raw = cfg.variables || {}, cache = {}, busy = new Set();
          const vars = new Proxy({}, {
            get: (_, k) => {
              if (typeof k !== 'string' || !(k in raw)) return undefined;
              if (!(k in cache)) {
                if (busy.has(k)) return undefined;
                busy.add(k);
                cache[k] = isT(raw[k]) ? run(raw[k], entity, vars) : raw[k];
              }
              return cache[k];
            },
            has: (_, k) => k in raw,
            ownKeys: () => Reflect.ownKeys(raw),
            getOwnPropertyDescriptor: (_, k) => k in raw ? { value: vars[k], enumerable: true, configurable: true } : undefined,
          });
          const out = {};
          for (const k of Object.keys(raw)) out[k] = vars[k];
          return out;
        };
        const stateOf = id => typeof id === 'string' ? (read.add(id), snap[id]) : undefined;
        let variables = evalVars(stateOf(isT(cfg.entity) ? undefined : cfg.entity));
        if (isT(cfg.entity)) {
          cfg.entity = run(cfg.entity, undefined, variables);
          variables = evalVars(stateOf(cfg.entity));
        }
        const entity = stateOf(cfg.entity);
        const walk = (j, key) => {
          if (isT(j)) { const r = run(j, entity, variables); return r === undefined ? null : r; }
          if (Array.isArray(j)) return j.map(x => walk(x, null));
          if (j && typeof j === 'object') {
            const o = {};
            for (const [k, v] of Object.entries(j)) {
              if (key === 'custom_fields' && v && typeof v === 'object' && v.card) o[k] = v;
              else if (k.endsWith('_action') && v && typeof v === 'object')
                o[k] = Object.assign({}, v, isT(v.navigation_path) ? { navigation_path: String(run(v.navigation_path, entity, variables) ?? '') } : {});
              else o[k] = walk(v, k);
            }
            return o;
          }
          return j;
        };
        const { variables: _, ...rest } = cfg;
        const out = walk(rest, null);
        out.variables = variables;
        return JSON.stringify({ config: out, read: [...read] });
      } });
    })();
    """#
}
