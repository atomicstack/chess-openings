import ChessKit
import SwiftUI

enum PieceTheme: String, CaseIterable {
    case sculpted, basic, glass

    var displayName: String { self == .glass ? "glass & marble" : rawValue }

    func assetName(color: Piece.Color, kind: Piece.Kind) -> String {
        let prefix = self == .sculpted ? "" : rawValue + "-"
        let side = color == .white ? "w" : "b"
        let piece = kind == .pawn ? "p" : kind.rawValue.lowercased()
        return prefix + side + piece
    }

    @ViewBuilder
    func artwork(color: Piece.Color, kind: Piece.Kind) -> some View {
        let piece = Image(assetName(color: color, kind: kind)).resizable().scaledToFit()
        if self == .glass && color == .white {
            // Keep the glass edges visible on pale squares and the promotion sheet.
            piece.shadow(color: .black.opacity(0.65), radius: 0.9, y: 0.5)
        } else {
            piece
        }
    }
}
