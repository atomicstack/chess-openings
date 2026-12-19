//
//  Chess_OpeningsUITests.swift
//  Chess OpeningsUITests
//
//  Created by matt on 2026-04-17.
//

import XCTest

final class Chess_OpeningsUITests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    @MainActor
    private func openPuzzle() -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        let punish = app.tabBars.buttons["punish"]
        XCTAssertTrue(punish.waitForExistence(timeout: 15))
        punish.tap()
        let line = app.buttons.matching(identifier: "punish-line").firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 20))
        line.tap()
        XCTAssertTrue(app.staticTexts["find the punish"].waitForExistence(timeout: 10))
        return app
    }

    @MainActor
    func test_punish_tab_opens_a_playable_line() {
        _ = openPuzzle()
    }

    @MainActor
    func test_piece_themes_preview_and_persist() {
        XCUIDevice.shared.orientation = .portrait
        let app = openPuzzle()
        app.buttons["settings"].tap()
        let pieces = app.buttons["piece-theme"]
        XCTAssertTrue(pieces.waitForExistence(timeout: 5))
        pieces.tap()
        let original = app.buttons["theme-sculpted"]
        XCTAssertTrue(original.waitForExistence(timeout: 5))
        let initial = ["sculpted", "basic"].first {
            app.buttons["theme-\($0)"].isSelected
        }
        XCTAssertNotNil(initial)
        func capture(_ name: String) {
            let preview = XCTAttachment(screenshot: app.screenshot())
            preview.name = name
            preview.lifetime = .keepAlways
            add(preview)
        }
        for name in ["sculpted", "basic"] {
            let option = app.buttons["theme-\(name)"]
            option.tap()
            XCTAssertTrue(option.isSelected)
            if name == "sculpted" { capture(name) }
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["theme-basic"].isHittable)
        XCTAssertTrue(app.buttons["theme-sculpted"].isHittable)
        XCUIDevice.shared.orientation = .portrait
        app.terminate()
        _ = openPuzzle()
        app.buttons["settings"].tap()
        app.buttons["piece-theme"].tap()
        XCTAssertTrue(app.buttons["theme-basic"].isSelected)
        capture("basic")
        if let initial {
            app.buttons["theme-\(initial)"].tap()
        }
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}
