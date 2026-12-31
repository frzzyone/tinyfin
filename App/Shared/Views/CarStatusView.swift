import SwiftUI

// The iPhone's (the Mac builds it for its tests). Not the Apple TV's: Xcode 16 refuses these control styles there.
#if !os(tvOS)
/// The Car section's status on a paired phone. Every state has the same shape, so the page does
/// not move as they come and go: a headline with the spinner over its end, then a slot that is
/// always as tall as the longest detail (and the Try Again button), whatever it holds; the bar of
/// what is being sent sits in that slot too.
struct CarStatusView: View {
    var headline: String
    var detail: String?
    var busy = false
    /// How far what is being sent to the car is (0 to 1): a bar in the slot's spare line.
    var progress: Double?
    var retry: (() -> Void)?

    /// The longest detail a state shows: the slot is sized by it.
    static let waitingDetail = "Downloads go to the car when it's on and this iPhone is open, or from your Sync to Car shortcut."

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(headline).scaledFont(size: 15, weight: .semibold).foregroundStyle(BrowserStyle.text)
                .padding(.trailing, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .trailing) { if busy { ProgressView().controlSize(.small) } }
            ZStack(alignment: .topLeading) {
                detailText(Self.waitingDetail).hidden().accessibilityHidden(true)
                retryButton {}.hidden().accessibilityHidden(true)
                // A one-line detail with the bar under it always fits, at any width.
                VStack(spacing: 6) { detailText(" "); ProgressView(value: 0) }.hidden().accessibilityHidden(true)
                if let retry {
                    retryButton(retry)
                } else if let detail {
                    detailText(detail)
                }
            }
            // Over the slot's last line, which the one-line details leave empty: the bar takes no room of its own.
            .overlay(alignment: .bottom) {
                if let progress, retry == nil {
                    ProgressView(value: progress).tint(BrowserStyle.accent)
                        .animation(.linear(duration: 0.5), value: progress)
                        .accessibilityLabel("Sending to the car")
                }
            }
        }
    }

    private func detailText(_ text: String) -> some View {
        Text(text).scaledFont(size: 13).foregroundStyle(BrowserStyle.dim)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func retryButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text("Try Again").scaledFont(size: 15) }
            .buttonStyle(.bordered).tint(.white).foregroundStyle(BrowserStyle.text).buttonBorderShape(.capsule)
    }
}
#endif
