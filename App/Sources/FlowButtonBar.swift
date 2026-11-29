import SwiftUI

/// The step's one action, as a large button fixed at the bottom of every step in the send
/// sheet, above the keyboard. A problem or a hint, if any, is said right above it, so the
/// button itself sits in the same place on every step.
struct FlowButtonBar: View {
    let title: LocalizedStringResource
    var systemImage: String?
    var problem: LocalizedStringResource?
    var hint: LocalizedStringResource?
    let action: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.warning)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let hint {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(action: action) {
                Group {
                    if let systemImage {
                        Label(title, systemImage: systemImage)
                    } else {
                        Text(title)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .primaryButton()
            .controlSize(.large)
            .fontWeight(.semibold)
            .foregroundStyle(.black)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

extension ShapeStyle where Self == Color {
    /// Filled surfaces under black text: bitcoin orange in both modes. The accent itself is
    /// deeper in light mode, where it is text and icons on white.
    static var accentFill: Color { Color("AccentFill") } // verbatim
}

extension View {
    /// The one primary button on a screen.
    func primaryButton() -> some View {
        buttonStyle(.glassProminent).tint(.accentFill)
    }

    /// A secondary button: glass with a thin accent frame. Plain `.glass` barely shows on a
    /// list row, and Apple has no framed glass style.
    func secondaryButton() -> some View {
        buttonStyle(.glass)
            .foregroundStyle(Color.accentColor)
            .overlay {
                Capsule()
                    .strokeBorder(Color.accentColor, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

#if DEBUG
#Preview("Button bars") {
    VStack(spacing: 40) {
        FlowButtonBar(title: "Next") {}
        FlowButtonBar(title: "Save anyway", problem: "Not the fingerprint you copied") {}
        FlowButtonBar(title: "Connecting…", hint: "Over Tor this can take a minute.") {}
    }
    .padding()
}
#endif
