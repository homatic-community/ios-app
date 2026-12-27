import Foundation
import Testing
@testable import HANative

@Suite struct ApexChartsTests {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Budapest")!
        return c
    }()

    func local(_ s: String) -> Date {
        let f = DateFormatter()
        f.calendar = cal; f.timeZone = cal.timeZone; f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s)!
    }

    @Test func durations() {
        typealias D = ApexSpec.Duration
        #expect(D.parse("1y") == D(value: 1, unit: .year))
        #expect(D.parse("5y") == D(value: 5, unit: .year))
        #expect(D.parse("12month") == D(value: 12, unit: .month))
        #expect(D.parse("1w") == D(value: 1, unit: .weekOfYear))
        #expect(D.parse("2d") == D(value: 2, unit: .day))
        #expect(D.parse("4h") == D(value: 4, unit: .hour))
        #expect(D.parse("30min") == D(value: 30, unit: .minute))
        #expect(D.parse("day") == D(value: 1, unit: .day))
        #expect(D.parse("") == nil && D.parse(nil) == nil && D.parse("3x") == nil && D.parse("0d") == nil)
    }

    @Test func statisticsDetection() {
        #expect(!ApexSpec(["series": [["entity": "sensor.a"]]]).usesStatistics)
        #expect(ApexSpec(["series": [["entity": "sensor.a", "statistics": ["type": "change"]]]]).usesStatistics)
        #expect(ApexSpec(["series": [["entity": "sensor.a", "group_by": ["func": "avg", "duration": "1d"]]]]).usesStatistics)
    }

    @Test func seriesDefaults() {
        let s = ApexSpec(["header": ["title": "T", "show": false], "series": [
            ["entity": "sensor.a", "type": "column", "yaxis_id": "kwh", "color": "#ff0000", "float_precision": 1,
             "statistics": ["type": "change", "period": "month"], "group_by": ["func": "sum", "duration": "1y"],
             "show": ["in_legend": false]],
            ["entity": "sensor.b"],
        ]])
        #expect(s.title == nil)
        #expect(s.series.count == 2)
        let a = s.series[0], b = s.series[1]
        #expect(a.kind == "column" && a.axis == "kwh" && a.precision == 1 && a.color != nil)
        #expect(a.statType == "change" && a.period == "month" && a.groupFunc == "sum" && a.groupBy?.unit == .year)
        #expect(!a.inLegend && a.inChart && a.statSource)
        #expect(b.kind == "line" && b.statType == "mean" && b.period == "hour" && b.groupBy == nil && !b.statSource)
    }

    @Test func windowEndsAtTheEndOfTheYear() {
        let s = ApexSpec(["graph_span": "5y", "span": ["end": "year"], "series": []])
        let (start, end) = s.window(now: local("2026-12-24 10:00"), cal: cal)
        #expect(end == local("2027-01-01 00:00"))
        #expect(start == local("2022-01-01 00:00"))
        let plain = ApexSpec(["graph_span": "2d", "series": []]).window(now: local("2026-12-24 10:00"), cal: cal)
        #expect(plain.0 == local("2026-12-22 10:00") && plain.1 == local("2026-12-24 10:00"))
    }

    @Test func groupByYearSums() {
        let pts: [(Date, Double)] = [
            (local("2021-12-01 00:00"), 99),            // before the window: dropped
            (local("2022-07-01 00:00"), 10), (local("2022-12-01 00:00"), 5),
            (local("2023-01-01 00:00"), 1), (local("2023-06-01 00:00"), 2),
            (local("2025-03-01 00:00"), 7),            // 2024 has no data → no bucket
        ]
        let out = ApexSpec.group(pts, by: .init(value: 1, unit: .year), func: "sum", from: local("2022-01-01 00:00"), cal: cal)
        #expect(out.map(\.0) == [local("2022-01-01 00:00"), local("2023-01-01 00:00"), local("2025-01-01 00:00")])
        #expect(out.map(\.1) == [15, 3, 7])
    }

    @Test func groupAlignsCalendarUnitsAndKeepsFixedSteps() {
        let pts: [(Date, Double)] = [(local("2026-12-01 05:00"), 1), (local("2026-12-01 07:00"), 3), (local("2026-12-01 09:00"), 5)]
        // a 1d bucket starts at midnight even when the window starts mid-day
        let day = ApexSpec.group(pts, by: .init(value: 1, unit: .day), func: "avg", from: local("2026-12-01 04:30"), cal: cal)
        #expect(day.map(\.0) == [local("2026-12-01 00:00")] && day.map(\.1) == [3])
        // 4h steps run from the window start
        let fixed = ApexSpec.group(pts, by: .init(value: 4, unit: .hour), func: "max", from: local("2026-12-01 04:00"), cal: cal)
        #expect(fixed.map(\.0) == [local("2026-12-01 04:00"), local("2026-12-01 08:00")] && fixed.map(\.1) == [3, 5])
    }

    @Test func reducers() {
        let v: [Double] = [4, 1, 3, 2]
        #expect(ApexSpec.reduce(v, "avg") == 2.5)
        #expect(ApexSpec.reduce(v, "min") == 1 && ApexSpec.reduce(v, "max") == 4 && ApexSpec.reduce(v, "sum") == 10)
        #expect(ApexSpec.reduce(v, "first") == 4 && ApexSpec.reduce(v, "last") == 2)
        #expect(ApexSpec.reduce(v, "delta") == 3 && ApexSpec.reduce(v, "diff") == -2)
        #expect(ApexSpec.reduce(v, "median") == 2.5 && ApexSpec.reduce([5, 1, 3], "median") == 3)
        #expect(ApexSpec.reduce([], "avg") == nil)
    }
}

@Suite struct ApexAxisTests {
    @Test func ticksRespectDecimals() {
        // 13…15 °C with decimals: 0 → whole degrees only
        let t = ApexSpec.ticks(13.2...15.1, count: 3, decimals: 0)
        #expect(t.values == [14, 15] && t.decimals == 0)
        #expect(Set(t.values).count == t.values.count)
    }

    @Test func ticksPickRoundSteps() {
        let kwh = ApexSpec.ticks(0...8100, count: 4, decimals: nil)
        #expect(kwh.values == [0, 2500, 5000, 7500] && kwh.decimals == 0)
        let cop = ApexSpec.ticks(0...4, count: 4, decimals: 1)
        #expect(cop.values == [0, 1, 2, 3, 4] && cop.decimals == 1)
        let small = ApexSpec.ticks(1.9...2.6, count: 3, decimals: nil)
        #expect(small.values == [2.0, 2.25, 2.5] && small.decimals == 2)
    }

    @Test func xDomainCoversWholeUnits() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Budapest")!
        let f = ISO8601DateFormatter()
        let d = ApexSpec.xDomain(start: f.date(from: "2026-06-01T09:41:00Z")!, end: f.date(from: "2026-12-01T09:41:00Z")!,
                                 unit: .month, cal: cal)
        #expect(d.lowerBound == f.date(from: "2026-05-31T22:00:00Z")!)   // Jun 1 local
        #expect(d.upperBound == f.date(from: "2026-12-31T23:00:00Z")!)   // Jan 1 local
    }

    @Test func xLabelsThinOutOnLongSpans() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Budapest")!
        let f = ISO8601DateFormatter()
        let d = { (s: String) in f.date(from: s)! }
        // 14 days → every 3rd day, 5 labels
        #expect(ApexSpec.xLabelStride(d("2026-12-12T23:00:00Z")...d("2026-12-26T23:00:00Z"), unit: .day, cal: cal) == 3)
        #expect(ApexSpec.xLabelStride(d("2026-12-21T23:00:00Z")...d("2026-12-26T23:00:00Z"), unit: .day, cal: cal) == 1)   // 5 days fit
        #expect(ApexSpec.xLabelStride(d("2021-12-31T23:00:00Z")...d("2026-12-31T23:00:00Z"), unit: .year, cal: cal) == 1)
        // 6-month span = 7 month buckets: short labels, all of them stay
        #expect(ApexSpec.xLabelStride(d("2026-05-31T22:00:00Z")...d("2026-12-31T23:00:00Z"), unit: .month, cal: cal) == 1)
    }
}

@Suite struct ApexNiceAxisTests {
    @Test func freeBoundsGrowToRoundTicks() {
        let (d, t) = ApexSpec.niceAxis(14.1...15.4, count: 3, decimals: 0, fixedMin: false, fixedMax: false)
        #expect(d == 14...16 && t.values == [14, 15, 16])
    }

    @Test func fixedBoundsStay() {
        let (d, t) = ApexSpec.niceAxis(0...4, count: 4, decimals: 1, fixedMin: true, fixedMax: true)
        #expect(d == 0...4 && t.values == [0, 1, 2, 3, 4])
        let (d2, _) = ApexSpec.niceAxis(0...8100, count: 4, decimals: nil, fixedMin: true, fixedMax: false)
        #expect(d2 == 0...10000)
    }
}

@Suite struct ApexLogAxisTests {
    @Test func decadesAroundTheValues() {
        let (d, t) = ApexSpec.logAxis([2.48, 13.6, 2318, 7401], min: nil, max: nil)
        #expect(d == 1...10000 && t.values == [1, 10, 100, 1000, 10000] && t.decimals == 0)
    }

    @Test func smallValuesAndZeros() {
        let (d, t) = ApexSpec.logAxis([0, -3, 0.4, 5], min: nil, max: nil)
        #expect(d == 0.1...10 && t.values == [0.1, 1, 10] && t.decimals == 1)
    }

    @Test func valuesUnderTheLogBottomAreNotDrawn() {
        #expect(!ApexSpec.drawable(0.071, log: true, domain: 0.5...200))        // 12-21 HMV áram hung below the axis
        #expect(ApexSpec.drawable(0.5, log: true, domain: 0.5...200))
        #expect(ApexSpec.drawable(-2, log: false, domain: 0...10))
    }

    @Test func configBoundsWin() {
        let (d, _) = ApexSpec.logAxis([3, 300], min: 1, max: 1000)
        #expect(d == 1...1000)
        #expect(ApexSpec.logAxis([], min: nil, max: nil).0 == 1...10)
    }
}

@Suite struct ApexConfigTests {
    @Test func logarithmicFromApexConfig() {
        // apexcharts-card only accepts it inside apex_config; the root key is the native shorthand
        #expect(ApexSpec(["yaxis": [["apex_config": ["logarithmic": true]]], "series": []]).axes.first?.log == true)
        #expect(ApexSpec(["yaxis": [["logarithmic": true]], "series": []]).axes.first?.log == true)
        #expect(ApexSpec(["yaxis": [["min": 1]], "series": []]).axes.first?.log == false)
    }
}

@Suite struct ApexHeaderTests {
    @Test func statesFollowTheHeader() {
        #expect(ApexSpec(["header": ["title": "T"], "series": []]).showStates)
        #expect(!ApexSpec(["header": ["title": "T", "show_states": false], "series": []]).showStates)
        #expect(!ApexSpec(["header": ["show": false], "series": []]).showStates)
        #expect(!ApexSpec(["series": []]).showStates)
    }

    @Test func seriesCanLeaveTheHeader() {
        let s = ApexSpec(["header": ["title": "T"], "series": [["entity": "sensor.a", "show": ["in_header": false]], ["entity": "sensor.b"]]])
        #expect(!s.series[0].inHeader && s.series[1].inHeader)
    }

    @Test func valueText() {
        #expect(ApexChartsCard.valueText(2318.3, precision: nil) == 2318.formatted(.number.precision(.fractionLength(0))))
        #expect(ApexChartsCard.valueText(2.48, precision: nil) == 2.48.formatted(.number.precision(.fractionLength(2))))
        #expect(ApexChartsCard.valueText(13.34, precision: 1) == 13.3.formatted(.number.precision(.fractionLength(1))))
    }
}
