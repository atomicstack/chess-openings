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
    func test_punish_tab_opens_a_playable_line() throws {
        let app = XCUIApplication()
        app.launch()
        let punish = app.tabBars.buttons["punish"]
        XCTAssertTrue(punish.waitForExistence(timeout: 15))
        punish.tap()
        let line = app.buttons.matching(identifier: "punish-line").firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 20))
        line.tap()
        XCTAssertTrue(app.staticTexts["find the punish"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}
