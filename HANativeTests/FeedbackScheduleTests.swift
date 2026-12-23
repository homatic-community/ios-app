import Foundation
import Testing
@testable import HANative

@MainActor
@Suite struct FeedbackScheduleTests {
    private func defaults() -> UserDefaults {
        let name = "feedback-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func days(_ n: Double) -> Date { t0.addingTimeInterval(n * 24 * 3600) }

    @Test func minorDropsPatch() {
        #expect(FeedbackSchedule.minor("0.2.3") == "0.2")
        #expect(FeedbackSchedule.minor("1.0") == "1.0")
    }

    @Test func dueTwoDaysAfterSetup() {
        let d = defaults()
        FeedbackSchedule.launch(d, onboarded: false, version: "0.2", now: t0)
        FeedbackSchedule.setupFinished(d, now: t0)
        #expect(FeedbackSchedule.due(d, version: "0.2", now: days(1.9)) == nil)
        #expect(FeedbackSchedule.due(d, version: "0.2", now: days(2)) == .autoSetup)
    }

    @Test func notBeforeOnboarding() {
        let d = defaults()
        FeedbackSchedule.launch(d, onboarded: false, version: "0.2", now: t0)
        #expect(FeedbackSchedule.due(d, version: "0.2", now: days(5)) == nil)
    }

    @Test func existingUsersCountFromTheUpdate() {
        let d = defaults()
        FeedbackSchedule.launch(d, onboarded: true, version: "0.2", now: t0)
        #expect(FeedbackSchedule.due(d, version: "0.2", now: days(1)) == nil)
        #expect(FeedbackSchedule.due(d, version: "0.2", now: days(2)) == .autoSetup)
    }

    @Test func answeredOncePerVersionThenAgainAfterUpdate() {
        let d = defaults()
        FeedbackSchedule.launch(d, onboarded: true, version: "0.2", now: t0)
        FeedbackSchedule.answered(d, version: "0.2")
        #expect(FeedbackSchedule.due(d, version: "0.2", now: days(10)) == nil)
        FeedbackSchedule.launch(d, onboarded: true, version: "0.3", now: days(10))
        #expect(FeedbackSchedule.due(d, version: "0.3", now: days(11)) == nil)
        #expect(FeedbackSchedule.due(d, version: "0.3", now: days(12)) == .autoVersion)
    }

    @Test func unansweredShowsTwice() {
        let d = defaults()
        FeedbackSchedule.launch(d, onboarded: true, version: "0.2", now: t0)
        FeedbackSchedule.shown(d, version: "0.2")
        #expect(FeedbackSchedule.due(d, version: "0.2", now: days(3)) != nil)
        FeedbackSchedule.shown(d, version: "0.2")
        #expect(FeedbackSchedule.due(d, version: "0.2", now: days(3)) == nil)
    }

    @Test func signOutRestartsTheSetupClock() {
        let d = defaults()
        FeedbackSchedule.launch(d, onboarded: true, version: "0.2", now: t0)
        FeedbackSchedule.reset(d)
        #expect(FeedbackSchedule.due(d, version: "0.2", now: days(5)) == nil)
        FeedbackSchedule.setupFinished(d, now: days(5))
        #expect(FeedbackSchedule.due(d, version: "0.2", now: days(7)) == .autoSetup)
    }
}
