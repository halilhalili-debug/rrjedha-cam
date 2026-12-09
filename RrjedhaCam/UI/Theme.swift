import SwiftUI

enum Theme {
    /// Ngjyra e markës "Rrjedha": gurkali (teal) i ujit që rrjedh.
    static let accent = Color(red: 0.10, green: 0.80, blue: 0.74)
    static let accentDeep = Color(red: 0.04, green: 0.36, blue: 0.48)
    static let live = Color(red: 0.96, green: 0.26, blue: 0.30)
    static let warning = Color(red: 1.0, green: 0.72, blue: 0.20)
    static let panel = Color.black.opacity(0.50)
    static let panelStroke = Color.white.opacity(0.12)

    static func statusColor(_ status: ConnectionStatus) -> Color {
        switch status {
        case .live: return live
        case .connecting, .reconnecting, .stopping: return warning
        case .failed: return Color.red
        case .idle: return accent
        }
    }
}

enum DisplayFormat {
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    static func kbps(_ value: Double) -> String {
        value >= 1000 ? String(format: "%.2f Mbps", value / 1000) : String(format: "%.0f kbps", value)
    }

    static func zoom(_ value: CGFloat) -> String {
        if value < 1 { return String(format: "%.1f×", Double(value)) }
        if abs(value - value.rounded()) < 0.05 { return "\(Int(value.rounded()))×" }
        return String(format: "%.1f×", Double(value))
    }

    static func megabytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Sfond i errët i rrumbullakosur për panelet mbi kamerë.
struct PanelBackground: ViewModifier {
    var cornerRadius: CGFloat = 14

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Theme.panel)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(Theme.panelStroke, lineWidth: 1)
                    )
            )
    }
}

extension View {
    func panel(cornerRadius: CGFloat = 14) -> some View {
        modifier(PanelBackground(cornerRadius: cornerRadius))
    }
}
