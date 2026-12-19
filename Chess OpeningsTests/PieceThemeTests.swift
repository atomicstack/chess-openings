import XCTest
import UIKit
import SwiftUI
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

    func test_board_colours_are_distinct_and_independent_of_pieces() {
        let settings = UserSettings()
        XCTAssertEqual(settings.boardPalette, .grey)
        settings.pieceTheme = .glass
        let palettes = [BoardPalette.grey] + BoardPalette.colours + BoardPalette.pastels
        XCTAssertEqual(palettes, BoardPalette.allCases)
        var colours = Set<Color>()
        for palette in palettes {
            settings.boardPalette = palette
            XCTAssertEqual(settings.boardPalette, palette)
            XCTAssertEqual(settings.pieceTheme, .glass)
            for light in [true, false] {
                XCTAssertTrue(colours.insert(palette.square(isLight: light)).inserted, palette.rawValue)
            }
        }
        settings.boardPaletteRaw = "unavailable"
        XCTAssertEqual(settings.boardPalette, .grey)
    }

    func test_existing_artwork_is_the_default_and_fallback() {
        let settings = UserSettings()
        XCTAssertEqual(settings.pieceTheme, .sculpted)
        XCTAssertEqual(settings.pieceTheme.assetName(color: .white, kind: .knight), "wn")
        settings.pieceTheme = .basic
        XCTAssertEqual(settings.pieceTheme.assetName(color: .black, kind: .pawn), "basic-bp")
        settings.pieceThemeRaw = "glass"
        XCTAssertEqual(settings.pieceTheme.assetName(color: .white, kind: .queen), "glass-wq")
        XCTAssertEqual(settings.pieceTheme.assetName(color: .black, kind: .king), "glass-bk")
        settings.pieceThemeRaw = "unavailable"
        XCTAssertEqual(settings.pieceTheme, .sculpted)
    }
}
