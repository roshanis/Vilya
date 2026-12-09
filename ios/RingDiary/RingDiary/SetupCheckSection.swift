import RingDiaryCore
import SwiftUI

/// Ring tab > Setup check (#129): one button that checks the ring, the last sync, the phone's database
/// and Your backups, then lists each as OK, Check or Problem with a Share button. The lines come from
/// `SetupCheck` and hold no readings, ring names or ids, so the result can be sent when asking for help.
/// It sends nothing to the ring and starts no sync. No status colour: a small symbol per line.
struct SetupCheckSection: View {
    @EnvironmentObject var ring: RingSyncModel
    @State private var lines: [SetupCheck.Line]?
    @State private var checking = false

    var body: some View {
        Section {
            Button {
                checking = true
                Task {
                    lines = await ring.setupCheck(now: Date())
                    checking = false
                }
            } label: {
                Label(lines == nil ? "Check setup" : "Check again", systemImage: "checklist")
            }
            .disabled(checking)
            if let lines {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.name).foregroundStyle(Ink.primary)
                            Text(line.detail).font(DashFont.caption).foregroundStyle(Ink.secondary)
                        }
                    } icon: {
                        Image(systemName: Self.symbol(line.status)).foregroundStyle(Ink.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(Self.word(line.status)), \(line.name), \(line.detail)")
                }
                ShareLink(item: SetupCheck.report(lines)) {
                    Label("Share the result", systemImage: "square.and.arrow.up")
                }
            }
        } header: {
            Text("Setup check").foregroundStyle(Ink.secondary)
        } footer: {
            Text("Shows no readings, names or ids, so you can send it when you ask for help.")
        }
        .font(DashFont.body)
        .listRowBackground(Surface.card)
    }

    static func symbol(_ status: SetupCheck.Status) -> String {
        switch status {
        case .ok: return "checkmark.circle"
        case .check: return "exclamationmark.circle"
        case .problem: return "xmark.octagon"
        }
    }

    static func word(_ status: SetupCheck.Status) -> String {
        switch status {
        case .ok: return "OK"
        case .check: return "Check"
        case .problem: return "Problem"
        }
    }
}
