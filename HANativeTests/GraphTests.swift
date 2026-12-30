import Foundation
import SwiftUI
import Testing
@testable import HANative

@Suite struct HistoryChartTests {
    let t0 = date("2026-12-01T00:00:00Z")
    func t(_ h: Double) -> Date { t0.addingTimeInterval(h * 3600) }

    @Test func numericIDsNeedMostlyNumbers() {
        let data: [String: [(Date, String)]] = [
            "sensor.a": [(t(0), "1"), (t(1), "unavailable"), (t(2), "3")],
            "sensor.b": [(t(0), "1"), (t(1), "x"), (t(2), "y")],
            "light.l": [(t(0), "on")],
        ]
        #expect(HistoryChart.numericIDs(["sensor.a", "sensor.b", "light.l", "sensor.none"], data) == ["sensor.a"])
    }

    @Test func historyGraphHeightFollowsGridRows() {
        #expect(HistoryGraphCard.chartHeight(nil, title: true) == 170)
        #expect(HistoryGraphCard.chartHeight(["grid_options": ["rows": "auto"]], title: true) == 170)
        #expect(HistoryGraphCard.chartHeight(["grid_options": ["rows": 2]], title: false) == 170)
        // 6 rows: 6 × 56 + 5 × 8 = 376, minus padding (24) and title (30).
        #expect(HistoryGraphCard.chartHeight(["grid_options": ["rows": 6]], title: true) == 322)
        #expect(HistoryGraphCard.chartHeight(["grid_options": ["rows": 6]], title: false) == 352)
    }

    @Test func smoothFewPointsExtendsToTheEnd() {
        #expect(HistoryChart.smooth([], start: t(0), end: t(10)).isEmpty)
        let out = HistoryChart.smooth([(t(1), 5)], start: t(0), end: t(10))
        #expect(out.map(\.0) == [t(1), t(10)] && out.map(\.1) == [5, 5])
    }

    @Test func smoothIsTimeWeighted() {
        // 0 until 6 h, then 10; 2.5 h buckets – the third (5…7.5 h) is 1 h of 0 and 1.5 h of 10 → 6
        let pts: [(Date, Double)] = [(t(0), 0), (t(6), 10), (t(8), 10)]
        let out = HistoryChart.smooth(pts, start: t(0), end: t(10), buckets: 4)
        #expect(out.map(\.1) == [0, 0, 0, 6, 10, 10])
        #expect(out.first?.0 == t(0)) // first raw point kept
        #expect(out.last?.0 == t(10))
        #expect(out[1].0 == t(1.25)) // bucket midpoint
    }

    @Test func smoothClipsToTheWindow() {
        let pts: [(Date, Double)] = [(t(-5), 2), (t(-1), 4), (t(2), 6)]
        let out = HistoryChart.smooth(pts, start: t(0), end: t(4), buckets: 2)
        // value in force from the start is 4 (set before the window), 6 from 2 h
        #expect(out.map(\.1) == [4, 6, 6])
    }

    @Test func chartFormats() {
        #expect(chartTimeFormat(span: 24 * 3600) == .dateTime.hour().minute())
        #expect(chartTimeFormat(span: 7 * 86400) == .dateTime.weekday(.abbreviated))
        #expect(chartTimeFormat(span: 30 * 86400) == .dateTime.month(.abbreviated).day())
        #expect(chartTimeFormat(span: 365 * 86400) == .dateTime.month(.abbreviated))
    }

    @Test func duration() {
        #expect(durationText(5400) == Duration.seconds(5400).formatted(.units(allowed: [.hours, .minutes], width: .narrow)))
        #expect(durationText(5400) != durationText(60))
    }
}

@Suite struct TimelineTests {
    let t0 = date("2026-12-01T00:00:00Z")
    func t(_ h: Double) -> Date { t0.addingTimeInterval(h * 3600) }

    @Test func spansAreClippedAndLabelled() {
        let e = entity("light.l", "on")
        let s = TimelineChart.spans(e, [(t(-2), "off"), (t(1), "on"), (t(3), "off"), (t(9), "on")], start: t(0), end: t(5))
        #expect(s.map(\.start) == [t(0), t(1), t(3)])
        #expect(s.map(\.end) == [t(1), t(3), t(5)])
        #expect(s.map(\.state) == ["Ki", "Be", "Ki"])
        #expect(s.allSatisfy { $0.row == "light.l" })
    }

    @Test func colors() {
        let l = entity("light.l", "off")
        #expect(TimelineChart.color(l, state: "on") == HAColor.amber)
        #expect(TimelineChart.color(l, state: "off") == .gray.opacity(0.45))
        #expect(TimelineChart.color(l, state: "unavailable") == .gray.opacity(0.15))
        let sel = entity("input_select.m", "a")
        // multi-state: stable per state, different for different states
        #expect(TimelineChart.color(sel, state: "eco") == TimelineChart.color(sel, state: "eco"))
        #expect(TimelineChart.color(sel, state: "eco") != TimelineChart.color(sel, state: "comfort"))
    }
}

@Suite struct ClimateSeriesTests {
    let t0 = date("2026-12-01T00:00:00Z")
    func t(_ h: Double) -> Date { t0.addingTimeInterval(h * 3600) }

    var series: ClimateSeries {
        ClimateSeries.parse([
            (t(0), "heat", ["current_temperature": 20, "temperature": 21, "hvac_action": "heating"]),
            (t(1), "heat", ["current_temperature": 20, "temperature": 21, "hvac_action": "idle"]),   // same temp: dropped
            (t(2), "off", ["current_temperature": 21, "hvac_action": "off"]),
            (t(3), "cool", ["current_temperature": 22, "temperature": 20, "hvac_action": "cooling"]),
        ], start: t(0), end: t(4))
    }

    @Test func measuredKeepsChangesAndReachesTheEnd() {
        #expect(series.measured.map(\.0) == [t(0), t(2), t(3), t(4)])
        #expect(series.measured.map(\.1) == [20, 21, 22, 22])
    }

    @Test func targetBreaksWhileOff() {
        #expect(series.target.map(\.0) == [t(0), t(2), t(3), t(4)])
        #expect(series.target.map(\.1) == [21, 21, 20, 20])
        #expect(series.target.map(\.2) == [1, 1, 2, 2])
        #expect(series.values(at: t(1)).target == 21)
        #expect(series.values(at: t(2.5)).target == nil) // off
        #expect(series.values(at: t(3.5)).target == 20)
    }

    @Test func activeSpans() {
        let s = series
        #expect(s.active.count == 2)
        #expect(s.active[0].start == t(0) && s.active[0].end == t(1) && !s.active[0].cooling)
        #expect(s.active[1].start == t(3) && s.active[1].end == t(4) && s.active[1].cooling)
        #expect(!s.isCooling)
        #expect(s.activeSeconds(from: t(0), to: t(4)) == 7200)
        #expect(s.activeSeconds(from: t(0.5), to: t(3.5)) == 3600)
        #expect(s.values(at: t(0.5)).active && !s.values(at: t(1.5)).active)
        #expect(s.values(at: t(2.5)).measured == 21)
    }

    @Test func empty() {
        let s = ClimateSeries.parse([], start: t(0), end: t(1))
        #expect(s.isEmpty && s.active.isEmpty)
        #expect(s.values(at: t(0.5)).measured == nil)
    }
}

@Suite struct ChartZoomTests {
    let s = date("2026-12-01T00:00:00Z"), e = date("2026-12-01T10:00:00Z")

    @Test func windows() {
        #expect(ChartZoom().window(start: s, end: e) == (s, e))
        #expect(!ChartZoom().isZoomed && ChartZoom(scale: 2).isZoomed)
        let z = ChartZoom(scale: 2, origin: s.addingTimeInterval(3600))
        #expect(z.window(start: s, end: e) == (s.addingTimeInterval(3600), s.addingTimeInterval(6 * 3600)))
        // origin past the end: clamped so the window still fits
        let late = ChartZoom(scale: 2, origin: e)
        #expect(late.window(start: s, end: e) == (s.addingTimeInterval(5 * 3600), e))
        let early = ChartZoom(scale: 4, origin: s.addingTimeInterval(-3600))
        #expect(early.window(start: s, end: e).0 == s)
    }
}
