import SwiftUI
import ChessKit

struct PieceThemePicker: View {
    @Binding var selection: PieceTheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    // The same opening for every set, with all twelve pieces visible.
    private static let position = Position(
        fen: "r1bqk2r/pppp1ppp/2n2n2/2b1p3/2B1P3/5N2/PPPP1PPP/RNBQK2R w KQkq - 6 5"
    ) ?? .standard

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
        .navigationTitle("pieces")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var preview: some View {
        BoardView(position: Self.position, theme: selection)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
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
                        Text(theme.rawValue)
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
        Image(theme.assetName(color: color, kind: kind))
            .resizable()
            .scaledToFit()
            .frame(width: 36, height: 36)
            .background(SquareView(isLight: color == .black, highlights: []))
            .accessibilityHidden(true)
    }
}
