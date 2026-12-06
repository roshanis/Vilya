import SwiftUI
import UniformTypeIdentifiers

/// First start, two ways in. "Set up with my ring" (the main button): the phone finds and reads its own
/// ring, with no Mac at all; the right way for a second person's phone, which must never be pointed at
/// someone else's Mac backups. "Use my Mac's backups folder": pick iCloud Drive > Colmi Ring Backups,
/// the folder the Mac already backs up to.
struct SetupView: View {
    @EnvironmentObject var model: SummaryModel
    @EnvironmentObject var ring: RingSyncModel
    @State var picking = false
    @ScaledMetric(relativeTo: .footnote) var badge: CGFloat = 26

    var body: some View {
        GeometryReader { page in
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xxl) {
                    BrandMark(size: 96)
                    VStack(alignment: .leading, spacing: Space.s) {
                        Text("Roshi Ring")
                            .font(.largeTitle.bold())
                            .foregroundStyle(Ink.primary)
                            .accessibilityAddTraits(.isHeader)
                        Text("Roshi Ring reads your ring over Bluetooth and works out your scores on this phone.")
                            .font(DashFont.body)
                            .foregroundStyle(Ink.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: Space.l) {
                        step(1, "Wear your ring and keep it close to this phone.")
                        step(2, "Tap Set up with my ring, then choose your ring's name in the list.")
                        step(3, "If your ring asks to pair with this iPhone, tap Pair.")
                    }
                    .dashCard()
                    if case .problem(let text) = model.state {
                        Banner(text: text, symbol: "exclamationmark.triangle")
                    }
                }
                .padding(.horizontal, Space.xxl)
                .padding(.vertical, Space.xxl)
                // Centred in the space above the button; it scrolls when the text is too large to fit.
                .frame(maxWidth: .infinity, minHeight: page.size.height, alignment: .leading)
            }
        }
        .background(Surface.page)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: Space.m) {
                Button {
                    ring.startWithRing()
                } label: {
                    // White on deep green; near-white on a raised green in dark mode (Surface.prominent).
                    Text("Set up with my ring")
                        .foregroundStyle(Ink.onProminent)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Surface.prominent)
                .controlSize(.large)
                Button {
                    picking = true
                } label: {
                    Text("Use my Mac's backups folder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                Label("Only if your own Mac syncs your ring. Roshi Ring only reads that folder and never changes it.",
                      systemImage: "lock")
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Space.xxl)
            .padding(.top, Space.m)
            .padding(.bottom, Space.s)
            .background(Surface.page)
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                model.usePickedFolder(url)
            }
        }
    }

    /// One numbered step: its number in a small disc, then the words. No symbol as well: the number is
    /// the one marker, and every step's words start at the same place.
    func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            Text("\(n)")
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Ink.primary)
                .frame(width: badge, height: badge)
                .background(Surface.track, in: Circle())
            Text(text)
                .font(DashFont.body)
                .foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(n). \(text)")
    }
}
