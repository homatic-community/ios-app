import Foundation
import Testing
@testable import HANative

@Suite struct TelemetryTests {
    @Test func errorKinds() {
        #expect(Telemetry.kind(HAError.timeout) == "timeout")
        #expect(Telemetry.kind(URLError(.networkConnectionLost)) == "url.-1005")
        // Bridged system errors: domain + code, never their text.
        #expect(Telemetry.kind(NSError(domain: NSPOSIXErrorDomain, code: 57, userInfo: [NSLocalizedDescriptionKey: "10.0.0.2"])) == "posix.57")
        #expect(Telemetry.kind(NSError(domain: NSOSStatusErrorDomain, code: -9806)) == "os.-9806")
        #expect(Telemetry.kind(NSError(domain: "kNWErrorDomainPOSIX", code: 54)) == "other.54")
        // The app's own Swift errors keep their type name.
        #expect(Telemetry.kind(HARest.Failure.tooLarge) == "Failure")
    }

    @Test func cardTypes() {
        #expect(Telemetry.cardType("distribution") == "distribution")
        #expect(Telemetry.cardType("custom:advanced-camera-card") == "custom:advanced-camera-card")
        #expect(Telemetry.cardType("custom:kovacs-garazs-card") == "custom:(other)")
        #expect(Telemetry.cardType("") == "(missing)")
    }
}
