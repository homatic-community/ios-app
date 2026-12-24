import Foundation
import SwiftUI
import UIKit
import Testing
@testable import HANative

/// Runs `fixtures/parity/{charts,apexcharts,energy,thermostat}.json`, the same vectors the Android `:core` tests run
/// (`ParityChartsTest`; each file's `$comment` documents its `fn`s). The scheme runs in one language (hu_HU): cases whose
/// `context.locale` names another language are skipped here; the vectors are all `hu`.
@MainActor
@Suite struct ParityChartsTests {
    static let language = Locale.current.language.languageCode?.identifier ?? "en"

    /// Evaluates every case of the area with the clock pinned to its `now`; `eval` returns the actual value as JSON.
    func run(_ area: String, _ eval: (ParityVectors.Case) throws -> JSON) throws {
        let vectors = try ParityVectors.load(area)
        var ran = 0
        for c in vectors.cases {
            if let locale = c.context["locale"]?.string, locale != Self.language { continue }
            let saved = Date.pinnedNow
            Date.pinnedNow = c.context["now"]?.string.map(date) ?? pinnedNow
            defer { Date.pinnedNow = saved }
            let actual = try eval(c)
            #expect(ParityVectors.equal(actual, c.expected, tolerance: c.tolerance), "\(area): \(c.name): expected \(c.expected), got \(actual)")
            ran += 1
        }
        #expect(ran > 0)
    }

    // MARK: - Helpers

    private func hex(_ color: Color?) -> JSON {
        guard let color else { return .null }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return .string(String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())))
    }

    private func str(_ s: String?) -> JSON { s.map { .string($0) } ?? .null }
    private func num(_ d: Double?) -> JSON { d.map { .number($0) } ?? .null }
    private func int(_ n: Int?) -> JSON { n.map { .number(Double($0)) } ?? .null }
    private func isoString(_ d: Date) -> JSON { .string(ISO8601DateFormatter().string(from: d)) }

    private func unitName(_ u: Calendar.Component) -> String {
        switch u {
        case .year: return "year"
        case .month: return "month"
        case .weekOfYear: return "week"
        case .day: return "day"
        case .hour: return "hour"
        case .minute: return "minute"
        case .second: return "second"
        default: return "other"
        }
    }

    private func unit(_ name: String) -> Calendar.Component {
        switch name {
        case "year": return .year
        case "month": return .month
        case "week": return .weekOfYear
        case "day": return .day
        case "hour": return .hour
        case "minute": return .minute
        default: return .second
        }
    }

    private func duration(_ d: ApexSpec.Duration?) -> JSON {
        guard let d else { return .null }
        return .object(["value": int(d.value), "unit": .string(unitName(d.unit))])
    }

    /// Europe/Budapest, like the scheme's time zone.
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Budapest")!
        return c
    }

    // MARK: - charts

    /// Hours since `context.t0` as a date.
    private func t(_ c: ParityVectors.Case, _ h: JSON?) -> Date {
        date(c.context["t0"]?.string ?? "2026-12-01T00:00:00Z").addingTimeInterval((h?.double ?? 0) * 3600)
    }

    private func hours(_ c: ParityVectors.Case, _ d: Date) -> JSON {
        .number(d.timeIntervalSince(t(c, 0)) / 3600)
    }

    private func rows(_ c: ParityVectors.Case, _ j: JSON?) -> [(Date, String)] {
        (j?.array ?? []).map { (t(c, $0[0]), $0[1]?.string ?? "") }
    }

    @Test func charts() throws {
        try run("charts") { c in
            let i = c.input
            switch c.fn {
            case "numericIDs":
                var data: [String: [(Date, String)]] = [:]
                for (id, r) in i["data"]?.object ?? [:] { data[id] = rows(c, r) }
                return .array(HistoryChart.numericIDs((i["ids"]?.array ?? []).compactMap(\.string), data).map { .string($0) })
            case "smooth":
                let pts = (i["points"]?.array ?? []).map { (t(c, $0[0]), $0[1]?.double ?? 0) }
                let out = HistoryChart.smooth(pts, start: t(c, i["start"]), end: t(c, i["end"]), buckets: i["buckets"]?.int ?? 150)
                return .array(out.map { .array([hours(c, $0.0), .number($0.1)]) })
            case "chartTimeFormat":
                let span = (i["spanHours"]?.double ?? 0) * 3600
                let f = chartTimeFormat(span: span)
                if f == .dateTime.hour().minute() { return "hourMinute" }
                if f == .dateTime.weekday(.abbreviated) { return "weekday" }
                if f == .dateTime.month(.abbreviated).day() { return "monthDay" }
                return "month"
            case "timelineSpans":
                let e = ParityVectors.entities(c.context)[i["entity"]!.string!]!
                let spans = TimelineChart.spans(e, rows(c, i["points"]), start: t(c, i["start"]), end: t(c, i["end"]))
                return .array(spans.map { .array([.string($0.row), hours(c, $0.start), hours(c, $0.end), .string($0.state)]) })
            case "timelineColor":
                let e = ParityVectors.entities(c.context)[i["entity"]!.string!]!
                let color = TimelineChart.color(e, state: i["state"]!.string!)
                if color == .gray.opacity(0.15) { return "unavailable" }
                if color == .gray.opacity(0.45) { return "inactive" }
                if color == HAColor.amber { return "active" }
                let idx = chartPalette.firstIndex { $0.opacity(0.75) == color }
                return .string("palette:\(idx ?? -1)")
            case "climate": return climate(c)
            case "chartZoom":
                let z = ChartZoom(scale: i["scale"]?.double ?? 1, origin: i["origin"].map { t(c, $0) })
                let w = z.window(start: t(c, i["start"]), end: t(c, i["end"]))
                return ["window": .array([hours(c, w.0), hours(c, w.1)]), "isZoomed": .bool(z.isZoomed)]
            case "entityList":
                return .array(entityList(i["config"]).map { .array([.string($0.0), str($0.1)]) })
            case "cssColor": return hex(MiniGraphCard.cssColor(i["s"]!.string!))
            case "statsRange":
                let r = StatsRange(hours: i["hours"]?.double ?? 0)
                return ["range": .string(r.rawValue), "seconds": .number(r.seconds), "meanPeriod": .string(r.meanPeriod),
                        "changePeriod": .string(r.changePeriod.name), "maxZoom": .number(r.maxZoom)]
            default: Issue.record("unknown fn \(c.fn)"); return .null
            }
        }
    }

    private func climate(_ c: ParityVectors.Case) -> JSON {
        let i = c.input
        let input: [(Date, String, [String: JSON])] = (i["rows"]?.array ?? []).map { (t(c, $0[0]), $0[1]?.string ?? "", $0[2]?.object ?? [:]) }
        let s = ClimateSeries.parse(input, start: t(c, i["start"]), end: t(c, i["end"]), humidity: i["humidity"]?.bool == true)
        var out: [String: JSON] = [
            "measured": .array(s.measured.map { .array([hours(c, $0.0), .number($0.1)]) }),
            "target": .array(s.target.map { .array([hours(c, $0.0), .number($0.1), int($0.2)]) }),
            "active": .array(s.active.map { .array([hours(c, $0.start), hours(c, $0.end), .bool($0.cooling)]) }),
            "isCooling": .bool(s.isCooling),
            "isEmpty": .bool(s.isEmpty),
        ]
        if let probes = i["probes"]?.array {
            out["values"] = .array(probes.map { p in
                let v = s.values(at: t(c, p))
                return ["measured": num(v.measured), "target": num(v.target), "active": .bool(v.active)]
            })
        }
        if let ranges = i["seconds"]?.array {
            out["seconds"] = .array(ranges.map { .number(s.activeSeconds(from: t(c, $0[0]), to: t(c, $0[1]))) })
        }
        return .object(out)
    }

    // MARK: - apexcharts

    private func ticksJSON(_ t: (values: [Double], decimals: Int)) -> JSON {
        ["values": .array(t.values.map { .number($0) }), "decimals": int(t.decimals)]
    }

    private func scaleJSON(_ s: (ClosedRange<Double>, (values: [Double], decimals: Int))) -> JSON {
        ["domain": .array([.number(s.0.lowerBound), .number(s.0.upperBound)]),
         "values": .array(s.1.values.map { .number($0) }), "decimals": int(s.1.decimals)]
    }

    @Test func apexcharts() throws {
        try run("apexcharts") { c in
            let i = c.input
            switch c.fn {
            case "duration": return duration(ApexSpec.Duration.parse(i["s"]?.string))
            case "spec":
                let s = ApexSpec(i["config"]!)
                var all: [String: JSON] = [
                    "usesStatistics": .bool(s.usesStatistics), "title": str(s.title), "showStates": .bool(s.showStates),
                    "stacked": .bool(s.stacked), "spanEnd": str(s.spanEnd), "span": duration(s.span),
                    "axes": .array(s.axes.map { ["id": str($0.id), "min": num($0.min), "max": num($0.max), "decimals": int($0.decimals), "log": .bool($0.log)] }),
                    "series": .array(s.series.map { x in
                        [
                            "entity": .string(x.entity), "kind": .string(x.kind), "axis": str(x.axis), "unit": str(x.unit),
                            "precision": int(x.precision), "color": hex(x.color), "statType": .string(x.statType), "period": .string(x.period),
                            "groupFunc": str(x.groupFunc), "groupBy": duration(x.groupBy), "inLegend": .bool(x.inLegend),
                            "inChart": .bool(x.inChart), "dataLabels": .bool(x.dataLabels), "inHeader": .bool(x.inHeader),
                            "statSource": .bool(x.statSource),
                        ]
                    }),
                ]
                if let fields = i["fields"]?.array?.compactMap(\.string) { all = all.filter { fields.contains($0.key) } }
                return .object(all)
            case "window":
                let w = ApexSpec(i["config"]!).window(now: date(i["now"]!.string!), cal: cal)
                return .array([isoString(w.0), isoString(w.1)])
            case "group":
                let pts = (i["points"]?.array ?? []).map { (date($0[0]!.string!), $0[1]!.double!) }
                let out = ApexSpec.group(pts, by: ApexSpec.Duration.parse(i["by"]?.string)!, func: i["func"]!.string!,
                                         from: date(i["from"]!.string!), cal: cal)
                return .array(out.map { .array([isoString($0.0), .number($0.1)]) })
            case "reduce":
                return num(ApexSpec.reduce((i["values"]?.array ?? []).compactMap(\.double), i["func"]!.string!))
            case "ticks":
                return ticksJSON(ApexSpec.ticks(i["lo"]!.double!...i["hi"]!.double!, count: i["count"]!.int!, decimals: i["decimals"]?.int))
            case "niceAxis":
                return scaleJSON(ApexSpec.niceAxis(i["lo"]!.double!...i["hi"]!.double!, count: i["count"]!.int!, decimals: i["decimals"]?.int,
                                                   fixedMin: i["fixedMin"]?.bool == true, fixedMax: i["fixedMax"]?.bool == true))
            case "logAxis":
                return scaleJSON(ApexSpec.logAxis((i["values"]?.array ?? []).compactMap(\.double), min: i["min"]?.double, max: i["max"]?.double))
            case "xDomain":
                let d = ApexSpec.xDomain(start: date(i["start"]!.string!), end: date(i["end"]!.string!), unit: unit(i["unit"]!.string!), cal: cal)
                return .array([isoString(d.lowerBound), isoString(d.upperBound)])
            case "periodUnit": return .string(unitName(ApexChartsCard.periodUnit(i["period"]?.string)))
            default: Issue.record("unknown fn \(c.fn)"); return .null
            }
        }
    }

    // MARK: - energy

    @Test func energy() throws {
        try run("energy") { c in
            let i = c.input
            switch c.fn {
            case "range":
                var r = EnergyRange(unit: EnergyRange.Unit(rawValue: i["unit"]!.string!)!, anchor: date(i["anchor"]!.string!))
                if let n = i["step"]?.int { r.step(n) }
                let iv = r.interval
                return ["bucket": .string(r.bucket), "bucketUnit": .string(unitName(r.bucketUnit)),
                        "start": isoString(iv.start), "end": isoString(iv.end), "isCurrent": .bool(r.isCurrent)]
            case "model":
                func ids(_ k: String) -> [String] { (i[k]?.array ?? []).compactMap(\.string) }
                let m = EnergyModel()
                m.gridFrom = ids("gridFrom"); m.gridTo = ids("gridTo"); m.solar = ids("solar")
                m.batteryOut = ids("batteryOut"); m.batteryIn = ids("batteryIn")
                var changes: [String: [Date: Double]] = [:]
                for (id, byDate) in i["changes"]?.object ?? [:] {
                    changes[id] = Dictionary(uniqueKeysWithValues: (byDate.object ?? [:]).map { (date($0.key), $0.value.double ?? 0) })
                }
                m.changes = changes
                var out: [String: JSON] = [
                    "fromGrid": .number(m.fromGrid), "toGrid": .number(m.toGrid), "solarTotal": .number(m.solarTotal),
                    "batteryOutTotal": .number(m.batteryOutTotal), "batteryInTotal": .number(m.batteryInTotal),
                    "consumption": .number(m.consumption),
                ]
                if let at = i["at"]?.array {
                    out["at"] = .array(at.map { q in
                        .number(m.at((q["ids"]?.array ?? []).compactMap(\.string), date(q["date"]!.string!)))
                    })
                }
                return .object(out)
            default: Issue.record("unknown fn \(c.fn)"); return .null
            }
        }
    }

    // MARK: - thermostat

    @Test func thermostat() throws {
        try run("thermostat") { c in
            let i = c.input
            switch c.fn {
            case "dialValue":
                let v = DialRing<EmptyView>.value(at: CGPoint(x: i["x"]!.double!, y: i["y"]!.double!),
                                                  center: CGPoint(x: i["cx"]!.double!, y: i["cy"]!.double!), previous: i["previous"]!.double!)
                return num(v)
            case "fraction": return .number((i["lo"]!.double!...i["hi"]!.double!).fraction(i["v"]!.double!))
            default: Issue.record("unknown fn \(c.fn)"); return .null
            }
        }
    }
}
