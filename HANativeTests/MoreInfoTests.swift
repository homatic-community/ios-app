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

@Suite struct ViewHeaderTests {
    let view: JSON = ["header": ["layout": "responsive", "card": ["type": "markdown", "content": "x"]],
                      "badges": [["type": "entity", "entity": "sensor.a"]]]

    @Test func responsiveHeaderPutsBadgesBesideTheTextWhenWide() {
        #expect(ViewRenderer.headerInRow(view, width: 1024))
        #expect(!ViewRenderer.headerInRow(view, width: 390))
        var start = view
        if case .object(var o) = start, case .object(var h)? = o["header"] { h["layout"] = "start"; o["header"] = .object(h); start = .object(o) }
        #expect(!ViewRenderer.headerInRow(start, width: 1024))
        #expect(!ViewRenderer.headerInRow(["header": view["header"]!], width: 1024))
    }
}
