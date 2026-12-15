// VilyaMac: adaptive macOS Light/Dark palette matching the iOS Roshi Ring aesthetic, plus a
// reusable SwiftUI ScoreRing view.
import SwiftUI

enum MacAppearance: String, CaseIterable, Identifiable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum MacPalette {
    static let readiness = Color(red: 0.16, green: 0.62, blue: 0.44)
    static let sleep = Color(red: 0.35, green: 0.44, blue: 0.85)
    static let activity = Color(red: 0.84, green: 0.50, blue: 0.16)
    static let heart = Color(red: 0.82, green: 0.28, blue: 0.34)
    static let deep = Color(red: 0.24, green: 0.32, blue: 0.72)
    static let rem = Color(red: 0.44, green: 0.62, blue: 0.92)
    static let light = Color(red: 0.62, green: 0.72, blue: 0.90)
    static let awake = Color(red: 0.86, green: 0.56, blue: 0.24)
    static let driftTint = Color(red: 0.82, green: 0.48, blue: 0.14)
}

struct ScoreRingView: View {
    let title: String
    let score: Int?
    let subtitle: String
    let color: Color
    var size: CGFloat = 92

    private var progress: Double {
        guard let score else { return 0 }
        return min(max(Double(score) / 100.0, 0), 1)
    }

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.10), lineWidth: 9)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(color, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 1) {
                    Text(score.map(String.init) ?? "–")
                        .font(.system(size: size * 0.30, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text(title)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: size, height: size)

            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .frame(maxWidth: 180)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) score \(score.map(String.init) ?? "unavailable"). \(subtitle)")
    }
}

struct MacCard<Content: View>: View {
    let title: String?
    @ViewBuilder let content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Text(title)
                    .font(.headline)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}
