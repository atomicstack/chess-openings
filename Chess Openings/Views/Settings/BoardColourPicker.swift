import SwiftUI

struct BoardColourPicker: View {
    @Binding var selection: BoardPalette
    let theme: PieceTheme
    @State private var showHighlights = false

    var body: some View {
        BoardPreviewPicker(theme: theme, palette: selection, showHighlights: showHighlights) {
            VStack(spacing: 16) {
                HStack {
                    option(.grey)
                    Spacer()
                    Toggle("move highlights", isOn: $showHighlights)
                        .fixedSize()
                        .font(.subheadline)
                }
                Divider()
                row(BoardPalette.colours)
                row(BoardPalette.pastels)
            }
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        }
        .navigationTitle("board colour")
    }

    private func row(_ palettes: [BoardPalette]) -> some View {
        HStack(spacing: 4) {
            ForEach(palettes, id: \.self) { palette in
                option(palette).frame(maxWidth: .infinity)
            }
        }
    }

    private func option(_ palette: BoardPalette) -> some View {
        Button {
            selection = palette
        } label: {
            VStack(spacing: 5) {
                VStack(spacing: 0) {
                    ForEach([true, false], id: \.self) { light in
                        HStack(spacing: 0) {
                            palette.square(isLight: light)
                            palette.square(isLight: !light)
                        }
                    }
                }
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 42, maxHeight: 42)
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay {
                    if selection == palette {
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(.primary, lineWidth: 2)
                            .padding(-3)
                    }
                }
                Text(palette.rawValue)
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(palette.rawValue)
        .accessibilityIdentifier("colour-\(palette.rawValue)")
        .accessibilityAddTraits(selection == palette ? .isSelected : [])
    }
}
