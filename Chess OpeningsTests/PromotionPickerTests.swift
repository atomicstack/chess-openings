import XCTest
import SwiftUI
@testable import Chess_Openings

@MainActor
final class PromotionPickerTests: XCTestCase {
    func test_promotion_picker_fits_compact_popover() {
        let picker = PromotionPickerView(side: .white) { _ in }
        let host = UIHostingController(rootView: picker)
        let size = host.sizeThatFits(in: CGSize(width: 390, height: 844))
        XCTAssertLessThanOrEqual(size.width, 272)
        XCTAssertLessThanOrEqual(size.height, 120)
    }
}
