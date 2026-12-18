import AppIntents

/// "Sync to Car", for a Shortcuts automation (car Bluetooth connects → Wait 45 s → Sync to Car).
/// Runs without opening the app: looks for the paired box for about 15 s, syncs, and leaves the
/// videos to the background session. Pairing and the questions that need the user wait for the
/// app to be opened.
struct SyncToCarIntent: AppIntent {
    static let title: LocalizedStringResource = "Sync to Car"
    static let description = IntentDescription("Sends your Tinyfin downloads to the car's media box and brings back what you watched there.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let car = CarSyncModel.current, car.isPaired else { return .result() }
        await car.sync(interactive: false, findFor: 15)
        return .result()
    }
}

struct TinyfinShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SyncToCarIntent(), phrases: ["Sync \(.applicationName) to the car", "\(.applicationName) sync to car"],
                    shortTitle: "Sync to Car", systemImageName: "car")
    }
}
