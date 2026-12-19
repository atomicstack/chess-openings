import SwiftUI
import ChessKit

struct BoardPreviewPicker<Choices: View>: View {
    let theme: PieceTheme
    let palette: BoardPalette
    var showHighlights = false
    @ViewBuilder let choices: Choices
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    // The same opening for every set, with all twelve pieces visible.
    private let position = Position(
        fen: "r1bqk2r/pppp1ppp/2n2n2/2b1p3/2B1P3/5N2/PPPP1PPP/RNBQK2R w KQkq - 6 5"
    ) ?? .standard

    private var highlights: [Square: Set<HighlightKind>] {
        guard showHighlights else { return [:] }
        let bishop = Square("c4")
        var result: [Square: Set<HighlightKind>] = [bishop: [.selected]]
        for square in Board(position: position).legalMoves(forPieceAt: bishop) {
            result[square] = position.piece(at: square) == nil ? [.legalTarget] : [.captureTarget]
        }
        return result
    }

    var body: some View {
        Group {
            if verticalSizeClass == .compact {
                HStack(spacing: 24) {
                    preview
                    ScrollView { choices }
                        .scrollBounceBehavior(.basedOnSize)
                }
                .padding()
            } else {
                ScrollView {
                    VStack(spacing: 24) {
                        preview
                        choices
                    }
                    .frame(maxWidth: 560)
                    .padding()
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var preview: some View {
        BoardView(position: position, theme: theme, palette: palette, highlights: highlights)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
