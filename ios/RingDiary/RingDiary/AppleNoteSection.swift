import RingDiaryCore
import SwiftUI

/// The Ring tab's "Morning note" card: the switch "Word my note with Apple Intelligence", one status
/// line, and what the switch does. The switch can be turned on only where Apple's on-device model can
/// run; turning it off works always. Every action goes to AppleNoteModel.
struct AppleNoteSection: View {
    @ObservedObject var apple = AppleNoteModel.shared

    var body: some View {
        Section {
            Toggle(AppleNoteTexts.toggle, isOn: Binding(get: { apple.switchOn }, set: { apple.setSwitch($0) }))
                .tint(Status.good)
                .disabled(!apple.switchOn && !apple.mayTurnOn)
                .id("appleNote")
            if apple.inFlight {
                HStack(spacing: Space.s) {
                    ProgressView()
                    Text("Wording today's note…").foregroundStyle(Ink.secondary)
                }
            } else if let line = apple.statusLine {
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text(AppleNoteTexts.sectionHeader).foregroundStyle(Ink.secondary)
        } footer: {
            Text(AppleNoteTexts.footer).foregroundStyle(Ink.secondary)
        }
        .listRowBackground(Surface.card)
        .onAppear { apple.refreshAvailability() }
    }
}
