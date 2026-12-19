import XCTest
import UIKit
import ChessKit
@testable import Chess_Openings

@MainActor
final class PieceThemeTests: XCTestCase {
    func test_every_theme_has_distinct_bundled_artwork_for_all_twelve_pieces() {
        var names = Set<String>()
        for theme in PieceTheme.allCases {
            for color in [Piece.Color.white, .black] {
                for kind in Piece.Kind.allCases {
                    let name = theme.assetName(color: color, kind: kind)
                    XCTAssertNotNil(UIImage(named: name), name)
                    XCTAssertTrue(names.insert(name).inserted, name)
                }
            }
        }
        XCTAssertEqual(names.count, 12 * PieceTheme.allCases.count)
    }

    func test_existing_artwork_is_the_default_and_fallback() {
        let settings = UserSettings()
        XCTAssertEqual(settings.pieceTheme, .sculpted)
        XCTAssertEqual(settings.pieceTheme.assetName(color: .white, kind: .knight), "wn")
        settings.pieceTheme = .basic
        XCTAssertEqual(settings.pieceTheme.assetName(color: .black, kind: .pawn), "basic-bp")
        settings.pieceThemeRaw = "unavailable"
        XCTAssertEqual(settings.pieceTheme, .sculpted)
    }
}
