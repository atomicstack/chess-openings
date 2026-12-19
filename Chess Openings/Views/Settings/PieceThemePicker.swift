import SwiftUI
import ChessKit

struct PieceThemePicker: View {
    @Binding var selection: PieceTheme
    let palette: BoardPalette

    var body: some View {
        BoardPreviewPicker(theme: selection, palette: palette) { choices }
            .navigationTitle("pieces")
    }

    private var choices: some View {
        VStack(spacing: 0) {
            ForEach(PieceTheme.allCases, id: \.self) { theme in
                if theme != PieceTheme.allCases.first {
                    Divider().padding(.leading, 100)
                }
                Button {
                    selection = theme
                } label: {
                    HStack(spacing: 12) {
                        HStack(spacing: 0) {
                            sample(theme, .white, .knight)
                            sample(theme, .black, .queen)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                        Text(theme.displayName)
                        Spacer()
                        Image(systemName: "checkmark")
                            .fontWeight(.semibold)
                            .foregroundStyle(.tint)
                            .opacity(selection == theme ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("theme-\(theme.rawValue)")
                .accessibilityAddTraits(selection == theme ? .isSelected : [])
            }
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private func sample(_ theme: PieceTheme, _ color: Piece.Color, _ kind: Piece.Kind) -> some View {
        theme.artwork(color: color, kind: kind)
            .frame(width: 36, height: 36)
            .background(SquareView(isLight: color == .black, highlights: [], palette: palette))
            .accessibilityHidden(true)
    }
}
