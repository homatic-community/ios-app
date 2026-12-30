import Foundation
import Testing
import UIKit
@testable import HANative

@Suite struct MoreInfoTests {
    @Test func cameraGoesFullScreenOnSidewaysIPad() {
        let wide = CGSize(width: 1180, height: 820), tall = CGSize(width: 820, height: 1180)
        #expect(DashboardScreen.cameraFullScreen("camera.bejarat", size: wide, idiom: .pad))
        #expect(!DashboardScreen.cameraFullScreen("camera.bejarat", size: tall, idiom: .pad))
        #expect(!DashboardScreen.cameraFullScreen("light.nappali", size: wide, idiom: .pad))
        // A phone turned sideways keeps the sheet (it goes edge to edge on its own).
        #expect(!DashboardScreen.cameraFullScreen("camera.bejarat", size: wide, idiom: .phone))
    }
}
