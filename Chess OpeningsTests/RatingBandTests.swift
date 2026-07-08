import XCTest
@testable import Chess_Openings

final class RatingBandTests: XCTestCase {
    func test_rawValues_areLowercaseAndMatchCorpus() {
        XCTAssertEqual(RatingBand.beginner.rawValue, "beginner")
        XCTAssertEqual(RatingBand.expert.rawValue, "expert")
        XCTAssertEqual(RatingBand.allCases.count, 4)
    }
    func test_orderIsAscending() {
        XCTAssertLessThan(RatingBand.beginner.order, RatingBand.expert.order)
    }
}
