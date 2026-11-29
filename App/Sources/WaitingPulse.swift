import SwiftUI

/// A slow fade out and in for what still waits for a block, so it reads as pending at a
/// glance. It stays still with Reduce Motion.
private struct WaitingPulse: ViewModifier {
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if isActive && !reduceMotion {
            content.phaseAnimator([1.0, 0.4]) { view, opacity in
                view.opacity(opacity)
            } animation: { _ in
                .easeInOut(duration: 1.4)
            }
        } else {
            content
        }
    }
}

extension View {
    func waitingPulse(_ isActive: Bool = true) -> some View {
        modifier(WaitingPulse(isActive: isActive))
    }
}
