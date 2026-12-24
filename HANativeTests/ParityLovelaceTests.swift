import Foundation
import Testing
@testable import HANative

/// Runs `fixtures/parity/{visibility,actions,dashboard}.json` with the Swift implementation; the Android `:core`
/// `ParityLovelaceTest` evaluates the same files.
@MainActor
@Suite struct ParityLovelaceTests {
    private func str(_ s: String?) -> JSON { s.map { JSON.string($0) } ?? .null }
    private func num(_ n: Int) -> JSON { .number(Double(n)) }
    private func counts(_ m: [String: Int]) -> JSON { .object(m.mapValues { JSON.number(Double($0)) }) }
    private func strings(_ a: [String]) -> JSON { .array(a.map { JSON.string($0) }) }

    @Test func visibility() throws {
        let v = try ParityVectors.load("visibility")
        #expect(!v.cases.isEmpty)
        for c in v.cases {
            let store = HAStore(mock: MockBackend())
            for (id, s) in c.context["entities"]?.object ?? [:] { store.entity(id).state = s["s"]?.string ?? "unknown" }
            let width = CGFloat(c.input["width"]?.double ?? 400)
            let actual: JSON
            switch c.fn {
            case "check": actual = .bool(Visibility.check(c.input["c"] ?? .null, store: store, width: width))
            case "isVisible": actual = .bool(Visibility.isVisible(c.input["conditions"], store: store, width: width))
            case "isShown": actual = .bool(Visibility.isShown(c.input["card"] ?? .null, store: store, width: width))
            case "mediaQuery": actual = .bool(Visibility.mediaQuery(c.input["query"]?.string ?? "", width: width))
            default: Issue.record("unknown fn \(c.fn)"); continue
            }
            #expect(ParityVectors.equal(actual, c.expected, tolerance: c.tolerance), "\(c.name) [\(c.fn)]: got \(actual)")
        }
    }

    @Test func actions() async throws {
        let v = try ParityVectors.load("actions")
        #expect(!v.cases.isEmpty)
        for c in v.cases {
            let i = c.input
            let actual: JSON
            switch c.fn {
            case "sourceKey": actual = str(Actions.sourceKey(i["config"] ?? .null, entityID: i["entityID"]?.string))
            case "sameKey":
                actual = .bool(Actions.sourceKey(i["a"] ?? .null, entityID: nil) == Actions.sourceKey(i["b"] ?? .null, entityID: nil))
            case "isToggleable": actual = .bool(Actions.isToggleable(i["domain"]?.string ?? ""))
            case "indexPopups":
                let ctx = DashboardContext()
                ctx.indexPopups(i["config"] ?? .null)
                actual = strings(ctx.popups.keys.sorted())
            case "resolve":
                let mock = MockBackend(states: c.context["entities"]?.object ?? [:])
                let store = await connectedStore(mock)
                let ctx = DashboardContext()
                let action = i["action"].flatMap { $0.isNull ? nil : $0 }
                Actions.perform(action, defaultAction: i["defaultAction"]?.string ?? "none", entityID: i["entityID"]?.string,
                                store: store, ctx: ctx, icon: i["icon"]?.string)
                let confirmation = ctx.pendingConfirmation?.text
                if i["confirm"]?.bool == true { ctx.pendingConfirmation?.run() }
                let want = c.expected["calls"]?.array?.count ?? 0
                if want > 0 { await waitUntil { mock.calls.count >= want } } else { try? await Task.sleep(nanoseconds: 100_000_000) }
                actual = .object([
                    "confirmation": str(confirmation), "moreInfoEntity": str(ctx.moreInfoEntity), "moreInfoIcon": str(ctx.moreInfoIcon),
                    "presentedPopup": str(ctx.presentedPopup), "navigateToPath": str(ctx.navigateToPath),
                    "calls": strings(mock.calls),
                ])
            default: Issue.record("unknown fn \(c.fn)"); continue
            }
            #expect(ParityVectors.equal(actual, c.expected, tolerance: c.tolerance), "\(c.name) [\(c.fn)]: got \(actual)")
        }
    }

    private func dashboards(_ j: JSON?) -> [DashboardInfo] {
        (j?.array ?? []).map { d in
            let path = d["urlPath"]?.string
            return DashboardInfo(urlPath: path, title: path ?? "Áttekintés", icon: nil, showInSidebar: d["showInSidebar"]?.bool ?? true,
                                 kind: d["kind"]?.string == "music" ? .music : .lovelace)
        }
    }

    @Test func dashboard() throws {
        let v = try ParityVectors.load("dashboard")
        #expect(!v.cases.isEmpty)
        for c in v.cases {
            let i = c.input
            let actual: JSON
            switch c.fn {
            case "order.ids": actual = strings(DashboardOrder.ids(i["raw"]?.string ?? ""))
            case "order.apply": actual = strings(DashboardOrder.apply(dashboards(i["dashboards"]), raw: i["raw"]?.string ?? "").map(\.id))
            case "order.tabs": actual = strings(DashboardOrder.tabs(dashboards(i["dashboards"])).map(\.id))
            case "compat.report":
                let r = DashboardCompatibility.report(config: i["config"] ?? .null)
                actual = .object([
                    "total": num(r.total), "supported": num(r.supported), "percent": num(r.percent),
                    "unsupported": counts(r.unsupported), "plugins": counts(r.plugins), "viaPlugin": counts(r.viaPlugin),
                    "incompatible": strings(r.incompatible.sorted()),
                    "unsupportedText": .string(r.unsupportedText), "viaPluginText": .string(r.viaPluginText),
                ])
            case "compat.percent":
                let unsupported = (i["unsupported"]?.object ?? [:]).mapValues { $0.int ?? 0 }
                actual = num(DashboardCompatibility.Report(total: i["total"]?.int ?? 0, unsupported: unsupported).percent)
            default: Issue.record("unknown fn \(c.fn)"); continue
            }
            #expect(ParityVectors.equal(actual, c.expected, tolerance: c.tolerance), "\(c.name) [\(c.fn)]: got \(actual)")
        }
    }
}
