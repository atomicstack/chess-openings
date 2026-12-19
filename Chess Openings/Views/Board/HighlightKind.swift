import SwiftUI

enum HighlightKind {
    case selected, legalTarget, hintFrom, hintTo, hintFromPulse, lastMove, captureTarget

    /// Fill color for rectangle-style highlights. `captureTarget` is
    /// rendered as a stroked circle instead (see `SquareView`), and
    /// `hintFromPulse` is rendered as a pulsing overlay driven by
    /// a `TimelineView` — both bypass the static-fill path.
    func overlayColor(on palette: BoardPalette) -> Color {
        switch self {
        case .selected:       return palette.moveAccent.opacity(palette == .grey ? 0.35 : 0.52)
        case .legalTarget:    return palette.moveAccent.opacity(palette == .grey ? 0.18 : 0.32)
        case .hintFrom:       return Color(red: 0.55, green: 0.92, blue: 0.55).opacity(0.50)
        case .hintTo:         return Color(red: 0.55, green: 0.92, blue: 0.55).opacity(0.30)
        case .hintFromPulse:  return .clear
        case .lastMove:       return Color(red: 0.95, green: 0.90, blue: 0.50).opacity(0.40)
        case .captureTarget:  return .clear
        }
    }
}
