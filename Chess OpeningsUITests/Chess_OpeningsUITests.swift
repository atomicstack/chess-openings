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
    private func capture(_ name: String) {
        let preview = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        preview.name = name
        preview.lifetime = .keepAlways
        add(preview)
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
        let themes = ["sculpted", "basic", "glass"]
        let initial = themes.first {
            app.buttons["theme-\($0)"].isSelected
        }
        XCTAssertNotNil(initial)
        for name in themes {
            let option = app.buttons["theme-\(name)"]
            option.tap()
            XCTAssertTrue(option.isSelected)
            if name != "glass" { capture(name) }
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        for name in themes {
            XCTAssertTrue(app.buttons["theme-\(name)"].isHittable)
        }
        XCUIDevice.shared.orientation = .portrait
        app.terminate()
        _ = openPuzzle()
        app.buttons["settings"].tap()
        app.buttons["piece-theme"].tap()
        XCTAssertTrue(app.buttons["theme-glass"].isSelected)
        capture("glass")
        if let initial {
            app.buttons["theme-\(initial)"].tap()
        }
    }

    @MainActor
    func test_board_colour_is_independent_and_persists() {
        XCUIDevice.shared.orientation = .portrait
        let app = openPuzzle()
        app.buttons["settings"].tap()
        let colours = app.buttons["board-colour"]
        XCTAssertTrue(colours.waitForExistence(timeout: 5))
        let pieces = app.buttons["piece-theme"]
        func selectedOption(_ prefix: String) -> String {
            let selected = NSPredicate(format: "identifier BEGINSWITH %@ AND selected == true", prefix)
            return app.buttons.matching(selected).firstMatch.identifier
        }

        pieces.tap()
        let originalPieces = selectedOption("theme-")
        app.buttons["theme-glass"].tap()
        app.navigationBars["pieces"].buttons.firstMatch.tap()
        colours.tap()
        let originalColour = selectedOption("colour-")
        for name in ["red", "green", "sky"] {
            let option = app.buttons["colour-\(name)"]
            option.tap()
            XCTAssertTrue(option.isSelected)
        }
        app.terminate()
        _ = openPuzzle()
        app.buttons["settings"].tap()
        XCTAssertTrue(colours.waitForExistence(timeout: 5))
        colours.tap()
        XCTAssertTrue(app.buttons["colour-sky"].isSelected)
        capture("colours")
        app.switches["move highlights"].firstMatch.tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        let landscape = NSPredicate { _, _ in app.frame.width > app.frame.height }
        let rotated = XCTNSPredicateExpectation(predicate: landscape, object: app)
        wait(for: [rotated], timeout: 5)
        XCTAssertTrue(app.buttons["colour-lilac"].isHittable)
        capture("highlights")
        XCUIDevice.shared.orientation = .portrait
        app.buttons[originalColour].tap()
        app.navigationBars["board colour"].buttons.firstMatch.tap()
        pieces.tap()
        XCTAssertTrue(app.buttons["theme-glass"].isSelected)
        app.buttons[originalPieces].tap()
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}
