import UIKit

/// Asks iOS to let work finish after the app leaves the screen or the phone locks. Without it the
/// app is suspended within seconds, so a car sync cut off mid-plan, or the hand-over of uploads to
/// the background sessions, never finished. iOS gives about 30 seconds; the call returned ends it.
enum BackgroundTime {
    @MainActor static func begin(_ name: String) -> @Sendable () -> Void {
        final class Assertion: @unchecked Sendable { var id: UIBackgroundTaskIdentifier = .invalid }
        let assertion = Assertion()
        let end: @Sendable () -> Void = {
            guard assertion.id != .invalid else { return }
            MainActor.assumeIsolated { UIApplication.shared.endBackgroundTask(assertion.id) }
            assertion.id = .invalid
        }
        assertion.id = UIApplication.shared.beginBackgroundTask(withName: name) { end() }
        return { DispatchQueue.main.async { end() } }
    }
}
