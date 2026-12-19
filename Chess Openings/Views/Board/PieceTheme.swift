import ChessKit

enum PieceTheme: String, CaseIterable {
    case sculpted, basic

    func assetName(color: Piece.Color, kind: Piece.Kind) -> String {
        let prefix = self == .sculpted ? "" : rawValue + "-"
        let side = color == .white ? "w" : "b"
        let piece = kind == .pawn ? "p" : kind.rawValue.lowercased()
        return prefix + side + piece
    }
}
