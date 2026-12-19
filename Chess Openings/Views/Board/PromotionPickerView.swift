import SwiftUI
import ChessKit

struct PromotionPickerView: View {
    let side: Side
    var theme: PieceTheme = .sculpted
    let onChoose: (Piece.Kind) -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text("promote to").font(.headline)
            HStack(spacing: 8) {
                ForEach([Piece.Kind.queen, .rook, .bishop, .knight], id: \.self) { kind in
                    Button { onChoose(kind) } label: {
                        Image(theme.assetName(color: side.ckColor, kind: kind))
                            .resizable().scaledToFit().frame(width: 48, height: 48)
                    }
                    .accessibilityLabel(kind.description.lowercased())
                }
            }
        }
        .padding(12)
    }
}
