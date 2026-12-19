import SwiftUI

enum BoardPalette: String, CaseIterable {
    case grey
    case red, orange, yellow, green, blue, purple
    case rose, peach, butter, mint, sky, lilac

    static let colours: [Self] = [.red, .orange, .yellow, .green, .blue, .purple]
    static let pastels: [Self] = [.rose, .peach, .butter, .mint, .sky, .lilac]

    private var squares: (light: Int, dark: Int) {
        switch self {
        case .grey:   (0x8B8B8B, 0x696969)
        case .red:    (0xE9B3A7, 0xAF4F50)
        case .orange: (0xF5C693, 0xC06C39)
        case .yellow: (0xF6DF98, 0xBC912D)
        case .green:  (0xCCDDB3, 0x60875A)
        case .blue:   (0xBED6E7, 0x4C77A5)
        case .purple: (0xD6C8E6, 0x8462A5)
        case .rose:   (0xF2DADA, 0xCC939F)
        case .peach:  (0xF6DFCA, 0xD5A07D)
        case .butter: (0xF9EEC4, 0xCEB36E)
        case .mint:   (0xDAEDE0, 0x89B5A2)
        case .sky:    (0xDDEBF5, 0x8EB1CE)
        case .lilac:  (0xE9E1F5, 0xB09DCB)
        }
    }

    func square(isLight: Bool) -> Color {
        let rgb = isLight ? squares.light : squares.dark
        return Color(red: Double(rgb >> 16) / 255,
                     green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }

    var captureRing: Color {
        switch self {
        case .red, .rose: .indigo.opacity(0.8)
        default: .red.opacity(0.5)
        }
    }

    var moveAccent: Color {
        switch self {
        case .blue, .purple, .sky, .lilac: .orange
        default: .blue
        }
    }
}
