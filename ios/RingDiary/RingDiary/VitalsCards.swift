import Accessibility
import Charts
import RingDiaryCore
import RingKit
import SwiftUI


// MARK: - Vitals

/// The five vitals as rows against the person's 14-day average. Tapping a row opens that vital's explainer card.
struct VitalsCard: View {
    let page: DayPage
    var isToday = false
    @AppStorage(DisplayPreferences.hideStressKey) private var hideStress = false
    @State var explainer: ExplainerRequest? = nil

    private var shownVitals: [VitalBlock] {
        hideStress ? page.vitals.filter { $0.kind != .stress } : page.vitals
    }

    var body: some View {
        // The caption under the rows says what they are compared with; the header doesn't repeat it.
        DashCard(title: "Readings") {
            VStack(alignment: .leading, spacing: 0) {
                if shownVitals.allSatisfy({ $0.value == nil }) {
                    EmptyState("No readings for this day.")
                } else {
                    if shownVitals.allSatisfy({ $0.mean == nil }) {
                        Text("Calibrating: your 14-day average appears once a value was recorded on 3 of the 14 days before.")
                            .font(.footnote).foregroundStyle(Ink.secondary).fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, Space.s)
                    }
                    ForEach(Array(shownVitals.enumerated()), id: \.element.id) { k, vital in
                        if k > 0 { Hairline() }
                        // Tapping a row opens that vital's explainer card. Stress is not in the strip, so on Today this
                        // row is the way to its card.
                        Button {
                            explainer = ExplainerRequest(explainer: Explainer(vital.kind), current: vital.spoken)
                        } label: {
                            VitalRow(vital: vital, isToday: isToday)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens a card that explains it.")
                    }
                }
                ChartCaption(DashboardWording.Caption.vitals)
                    .padding(.top, Space.s)
            }
        }
        .sheet(item: $explainer) { r in
            ExplainerCard(explainer: r.explainer, current: r.current)
        }
    }
}

/// One vital, in three lines that each get the row's full width beside the symbol, so nothing can squeeze
/// the name:
///   1. its symbol (in the metric's colour) and name on the left, the value and unit on the right (the
///      value never wraps; the name wraps at word boundaries if it must);
///   2. how it compares with the person's 14-day average ("↗ 4 bpm above your 14-day average 60"), under
///      the name and aligned with it;
///   3. why it matters, in grey.
/// At accessibility sizes the value moves under the name. With no value, one quiet line in its place.
struct VitalRow: View {
    let vital: VitalBlock
    var isToday = false
    @AppStorage(UnitSystem.storageKey) private var unitSystemRaw = UnitSystem.metric.rawValue
    @Environment(\.dynamicTypeSize) var typeSize

    private var unitSystem: UnitSystem { UnitSystem.from(raw: unitSystemRaw) }

    private var displayValue: Double? {
        guard let v = vital.value else { return nil }
        return vital.kind == .temperature ? UnitFormatting.temperatureValue(celsius: v, system: unitSystem) : v
    }

    private var displayUnit: String {
        vital.kind == .temperature ? UnitFormatting.temperatureUnit(system: unitSystem) : vital.kind.unit
    }

    private func comparisonMessage(_ c: VitalComparison) -> String {
        if vital.kind == .temperature && unitSystem == .imperial, let v = vital.value {
            return UnitFormatting.temperatureComparisonLine(valueC: v, meanC: vital.mean, system: .imperial)
        }
        return c.text
    }

    /// A shape per vital, so two similar colours (resting heart rate, skin temperature) never have to
    /// tell the rows apart on their own.
    static func symbol(_ kind: VitalKind) -> String {
        switch kind {
        case .restingHR: return "heart.fill"
        case .hrv: return "waveform.path"
        case .temperature: return "thermometer.medium"
        case .spo2: return "drop.fill"
        case .stress: return "brain.head.profile"
        }
    }

    /// What the value's place says when the day has no value: today's stress simply hasn't been
    /// recorded yet in the morning.
    private var missingText: String {
        isToday && vital.kind == .stress ? "Not yet today" : "No reading"
    }

    var body: some View {
        let k = vital.kind
        let c = vital.comparison
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Image(systemName: Self.symbol(k))
                .font(.footnote)
                .foregroundStyle(Metric.vital(k))
                .frame(width: 18)
                .accessibilityHidden(true)
            // Everything after the symbol shares one leading edge, so the comparison and the hint line up
            // with the name's text and use the whole width of the row.
            VStack(alignment: .leading, spacing: Space.xs) {
                VStack(alignment: .leading, spacing: 2) {
                    titleLine(k)
                    if vital.value != nil {
                        comparison(c)
                    }
                }
                Text(k.why)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, Space.m)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(k.label)
        .accessibilityValue(displayValue == nil ? missingText
            : "\(DashboardWording.number(displayValue, decimals: k.decimals)) \(displayUnit). \(comparisonMessage(c)). \(k.why)")
    }

    /// The name with the value on its right; at accessibility sizes, the value under the name.
    @ViewBuilder private func titleLine(_ k: VitalKind) -> some View {
        let name = Text(k.label)
            .font(DashFont.body.weight(.semibold))
            .foregroundStyle(Ink.primary)
            .fixedSize(horizontal: false, vertical: true)
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                name
                reading(k)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                name
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Short by construction ("64 bpm", "36.5 °C", "No reading"): sized first and kept on one
                // line, and the name takes the rest of the row.
                reading(k)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
    }

    /// The value and its unit, or one quiet line when there is none (not a bold dash: it reads as a
    /// minus sign). Next to the name it is kept on one line (see titleLine); under the name, at
    /// accessibility sizes, "No reading" and "Not yet today" may wrap between words rather than be cut
    /// short on a narrow phone. The number itself never wraps.
    @ViewBuilder private func reading(_ k: VitalKind) -> some View {
        if displayValue == nil {
            Text(missingText).font(.footnote).foregroundStyle(Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: displayUnit == "%" ? 1 : 3) {
                Text(DashboardWording.number(displayValue, decimals: k.decimals))
                    .font(DashFont.rowNumber).foregroundStyle(Ink.primary)
                if !displayUnit.isEmpty {
                    Text(displayUnit).font(DashFont.unit).foregroundStyle(Ink.secondary)
                }
            }
            .lineLimit(1)
        }
    }

    /// Steady is plain grey; better is green with an arrow; notable is amber with an arrow. While there
    /// is no 14-day average yet, just "Calibrating". The sentence wraps at word boundaries under the name.
    @ViewBuilder private func comparison(_ c: VitalComparison) -> some View {
        let up = (vital.value ?? 0) > (vital.mean ?? 0)
        let summary = comparisonMessage(c)
        if vital.value != nil && vital.mean == nil {
            Text("Calibrating").font(.footnote).foregroundStyle(Ink.secondary)
        } else {
            switch c.tone {
            case .better, .notable:
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Image(systemName: up ? "arrow.up.right" : "arrow.down.right").imageScale(.small)
                    Text(summary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote)
                .foregroundStyle(c.tone == .better ? Status.goodInk : Status.fairInk)
            case .steady, .none:
                Text(summary).font(.footnote).foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The vitals strip in Today's hero, between the score rings and the morning note: resting heart rate,
/// HRV, skin temperature and blood oxygen, each with its symbol (mark colour) and short name (ink), the
/// value large, and a tiny comparison with the person's 14-day average under it ("↓3", "↑2", "same"; nothing
/// while calibrating). The values are the Vitals card's own blocks, so both always agree. Tapping any
/// column opens that vital's explainer card. One row of four where it fits; two by two at larger text
/// sizes or on a narrow phone; one under the other at the largest sizes. VoiceOver reads one sentence per
/// column.
struct VitalStrip: View {
    let vitals: [VitalBlock]
    var onTap: (VitalKind) -> Void = { _ in }
    @AppStorage(UnitSystem.storageKey) private var unitSystemRaw = UnitSystem.metric.rawValue

    private var unitSystem: UnitSystem { UnitSystem.from(raw: unitSystemRaw) }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            // Each column at its own width, the room left shared out between them.
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(vitals.enumerated()), id: \.element.id) { k, vital in
                    if k > 0 { Spacer(minLength: Space.s) }
                    column(vital, wraps: false)
                }
            }
            Grid(alignment: .topLeading, horizontalSpacing: Space.l, verticalSpacing: Space.m) {
                GridRow {
                    cell(0)
                    cell(1)
                }
                GridRow {
                    cell(2)
                    cell(3)
                }
            }
            VStack(alignment: .leading, spacing: Space.m) {
                ForEach(vitals) { vital in
                    column(vital, wraps: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder private func cell(_ k: Int) -> some View {
        if vitals.indices.contains(k) {
            column(vitals[k], wraps: false)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func column(_ vital: VitalBlock, wraps: Bool) -> some View {
        let k = vital.kind
        return Button { onTap(k) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Image(systemName: VitalRow.symbol(k))
                        .imageScale(.small)
                        .foregroundStyle(Metric.vital(k))
                    Text(k.shortLabel)
                        .foregroundStyle(Metric.vitalInk(k))
                        .lineLimit(wraps ? nil : 1)
                }
                .font(.footnote.weight(.semibold))
                if let raw = vital.value {
                    let value = k == .temperature ? UnitFormatting.temperatureValue(celsius: raw, system: unitSystem) : raw
                    let unit = k == .temperature ? UnitFormatting.temperatureUnit(system: unitSystem) : k.unit
                    HStack(alignment: .firstTextBaseline, spacing: unit == "%" ? 1 : 2) {
                        Text(DashboardWording.number(value, decimals: k.decimals))
                            .font(DashFont.rowNumber)
                            .foregroundStyle(Ink.primary)
                        Text(unit)
                            .font(DashFont.unit)
                            .foregroundStyle(Ink.secondary)
                    }
                    .lineLimit(1)
                } else {
                    // A quiet dash, never a bold one (it would read as a minus sign).
                    Text("–")
                        .font(.system(.title3, design: .rounded))
                        .foregroundStyle(Ink.secondary)
                }
                let shortDelta = (k == .temperature && unitSystem == .imperial)
                    ? UnitFormatting.temperatureShortDelta(valueC: vital.value, meanC: vital.mean, system: .imperial)
                    : vital.short
                if let short = shortDelta {
                    Text(short)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(Self.toneInk(vital.comparison.tone))
                        .lineLimit(1)
                }
            }
            .fixedSize(horizontal: false, vertical: wraps)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(vital.spoken)
        .accessibilityHint("Opens a card that explains it.")
    }

    /// The same colours as the Vitals card's comparison: better in green, notable in amber (each with
    /// its arrow), steady in grey.
    static func toneInk(_ tone: VitalComparison.Tone) -> Color {
        switch tone {
        case .better: return Status.goodInk
        case .notable: return Status.fairInk
        case .steady, .none: return Ink.secondary
        }
    }
}
