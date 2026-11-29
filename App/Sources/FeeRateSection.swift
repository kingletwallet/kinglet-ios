import KingletKit
import SwiftUI

/// The fee rate for Send and Speed up. By default the server's estimates as choices in sat/vB,
/// to a tenth, only those that differ, so there is never a choice that is not one; with
/// Advanced on, a number field. Either way the rate ends up in `text`, which the caller reads
/// with `SatPerVB(_:)`.
struct FeeRateSection: View {
    let fees: FeeInfo?
    let problem: ConnectionProblem?
    /// The lowest rate allowed here: for a speed up, the old rate plus 1.
    var floor: SatPerVB = 0
    @Binding var text: String
    var editing: FocusState<Bool>.Binding
    @AppStorage("showDetails") private var advanced = false

    var body: some View {
        Section {
            if advanced {
                TextField("sat/vB", text: $text)
                    .focused(editing)
                    .keyboardType(.decimalPad)
                    .font(.body.monospacedDigit())
            } else if let fees {
                let choices = fees.choices(atLeast: floor)
                if choices.count > 1 {
                    Picker("Fee", selection: selection) {
                        ForEach(choices, id: \.rate) { Text("\($0.rate.formatted()) sat/vB").tag($0.rate) }
                    }
                    .pickerStyle(.segmented)
                } else {
                    LabeledContent("Fee rate", value: "\(choices[0].rate.formatted()) sat/vB")
                }
            }
        } header: {
            Text(advanced ? "Fee rate (sat/vB)" : "Fee")
        } footer: {
            footer
        }
        .onChange(of: fees) { start() }
        .onAppear { start() }
    }

    @ViewBuilder private var footer: some View {
        if let problem {
            Text("\(problem.title). \(problem.advice)").foregroundStyle(.warning)
        } else if let fees {
            if advanced {
                // Above the relay minimum the floor is the replacement's own, not the server's.
                let floorText: LocalizedStringResource = floor > fees.minimum
                    ? "At least \(floor.formatted()) sat/vB to replace your transaction." : "Your server relays from \(fees.minimum.formatted()) sat/vB."
                if let suggested = fees.suggested {
                    Text("\(floorText) It estimates \(suggested.formatted()) sat/vB for about 6 blocks.")
                } else {
                    Text(floorText)
                }
            } else if let choice = fees.choices(atLeast: floor).first(where: { $0.rate == SatPerVB(text) }) {
                Text(choice.blocks.map { "Within about \($0) blocks, by your server's estimate." }
                     ?? "The least your server relays. It has no estimate now.")
            }
        } else {
            Text("Asking your server…")
        }
    }

    private var selection: Binding<SatPerVB> {
        Binding(get: { SatPerVB(text) ?? 0 }, set: { text = $0.formatted() })
    }

    /// Starts from the server's choice for about 6 blocks, unless a rate is already set that
    /// the choices offer (or, with Advanced, any rate at all).
    private func start() {
        guard let fees else { return }
        let offered = fees.choices(atLeast: floor).map(\.rate)
        if text.isEmpty || (!advanced && !(SatPerVB(text).map(offered.contains) ?? false)) {
            text = fees.preferred(atLeast: floor).rate.formatted()
        }
    }
}

#if DEBUG
/// The section in a Form, with the state the caller would keep.
private struct FeeRatePreview: View {
    let fees: FeeInfo?
    var problem: ConnectionProblem?
    @State private var text = ""
    @FocusState private var editing: Bool

    var body: some View {
        Form { FeeRateSection(fees: fees, problem: problem, text: $text, editing: $editing) }
    }
}

#Preview("Asking the server") { FeeRatePreview(fees: nil) }
#Preview("Choices") { FeeRatePreview(fees: FeeInfo(minimum: 1, suggested: 1.1, fast: 1.3, slow: 1)) }
#Preview("Server error") { FeeRatePreview(fees: nil, problem: .slowServer("timed out")) }
#endif
