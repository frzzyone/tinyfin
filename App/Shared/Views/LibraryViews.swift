import JellyfinKit
import SwiftUI

struct InlineError: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(BrowserStyle.muted)
            Button("Retry", action: retry)
        }
        .frame(maxWidth: .infinity)
    }
}
