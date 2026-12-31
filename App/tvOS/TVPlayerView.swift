import AVFoundation
import AVKit
import JellyfinKit
import PlayerCore
import SwiftUI

/// The full-screen player, driven by the remote. Click or Play/Pause toggles; clicking left or
/// right skips 10 s back or 30 s on; held, it keeps moving until let go; a swipe scrubs (a click commits, Back cancels); swiping or
/// clicking down (or a controller's d-pad down or Y) opens the panel (Info, Subtitles, Quality,
/// Audio); a controller's L1/R1 step through chapters; Back closes the panel, then the player.
struct TVPlayerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    let onClose: () -> Void
    @State private var transportUntil = Date().addingTimeInterval(4)
    @State private var scrub: (start: Double, target: Double)?
    /// The scrub on screen was started by holding an arrow: letting go plays from its target.
    @State private var holdScrubs = false
    @State private var panel: PanelTab?
    @FocusState private var focus: PanelTab?
    /// The end screen's or the error screen's first button, which takes the remote while one of them is up.
    @FocusState private var firstButton: Bool

    private var player: PlaybackController { model.player }

    /// The end screen or the error screen is up: its buttons have the remote, not the picture (which would
    /// turn Select into Play Again and the arrows into skips).
    private var showsButtons: Bool {
        if case .failed = player.status { return true }
        return player.status == .ended
    }

    enum PanelTab: String, CaseIterable, Identifiable {
        case info = "Info", subtitles = "Subtitles", quality = "Quality", audio = "Audio", chapters = "Chapters",
             speed = "Speed"
        var id: String { rawValue }
    }

    var body: some View {
        ZStack {
            TVRemoteSurface(layer: player.engine?.displayLayer, takesFocus: panel == nil && !showsButtons, onCommand: handle)
            SubtitleOverlay(text: player.subtitleText, bitmap: player.subtitleBitmap, videoSize: player.videoSize,
                            bars: player.pictureBars)
            if player.status == .loading || player.status == .buffering {
                VStack(spacing: 16) {
                    ProgressView()
                    if let detail = player.loadingDetail {
                        Text(detail).font(.system(size: 24)).foregroundStyle(.white.opacity(0.8))
                    }
                }
                .allowsHitTesting(false)
            }
            if case .failed(let message) = player.status {
                VStack(spacing: 20) {
                    Label(message, systemImage: "exclamationmark.triangle.fill").font(.system(size: 28))
                    HStack(spacing: 24) {
                        Button("Retry") { player.retry() }.focused($firstButton)
                        Button("Close", action: onClose)
                    }
                }
                .padding(40)
                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 24))
                .onExitCommand(perform: onClose)
            } else if player.status == .ended {
                VStack(spacing: 20) {
                    Label("Watched", systemImage: "checkmark.circle.fill").font(.system(size: 28, weight: .semibold))
                    HStack(spacing: 24) {
                        if player.upNext != nil {
                            Button("Next Episode") { model.playNext() }.focused($firstButton)
                            Button("Play Again") { player.togglePlayPause() }
                        } else {
                            Button("Play Again") { player.togglePlayPause() }.focused($firstButton)
                        }
                        Button("Close", action: onClose)
                    }
                }
                .padding(40)
                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 24))
                .onExitCommand(perform: onClose)
            } else {
                TimelineView(.periodic(from: .now, by: 0.5)) { context in
                    if showsTransport(at: context.date) { transport.transition(.opacity) }
                }
                .allowsHitTesting(false)
            }
            if let skip = player.skip, panel == nil, !showsButtons { skipPill(skip) }
            if let panel { panelView(panel).transition(.move(edge: .top).combined(with: .opacity)) }
        }
        .overlay(alignment: .top) { SwitchErrorCapsule(player: player, font: .system(size: 26)).padding(.top, 60) }
        .ignoresSafeArea()
        .background(.black)
        .playbackAudioSession(player)
        .onDisappear { DisplayMatch.reset() }
        .onChange(of: player.isPlaying) { _, _ in player.nowPlaying.update() }
        // The buttons are in the view once this runs; the picture takes the remote back by itself when they go.
        // A panel still open then closes: the film it was about has ended or failed behind it.
        .onChange(of: showsButtons) { _, shown in
            guard shown else { return }
            if panel != nil { closePanel() }
            firstButton = true
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { player.enteredBackground() }
            if phase == .active { player.returnedToForeground() }
        }
        .onChange(of: player.status) { _, status in if status == .playing { showTransport() } }
        .keepsScreenOn(while: player.status)
        #if DEBUG
        .task {
            // Screenshot hooks: TJ_TV_PANEL=Info|Subtitles|Quality|Audio opens the panel once playing;
            // TJ_AUTOSTOP=<seconds> closes the player as Back would, so the server stops transcoding.
            let env = ProcessInfo.processInfo.environment
            // TJ_SCRUB=<seconds> holds a swipe's target at that time.
            if let time = env["TJ_SCRUB"].flatMap(Double.init) {
                try? await Task.sleep(for: .seconds(4))
                scrub = (player.currentTime, time)
            }
            if let name = env["TJ_TV_PANEL"], let tab = PanelTab(rawValue: name) {
                try? await Task.sleep(for: .seconds(4))
                openPanel(tab)
            }
            if let seconds = env["TJ_AUTOSTOP"].flatMap(Double.init) {
                try? await Task.sleep(for: .seconds(seconds))
                onClose()
            }
        }
        #endif
    }

    /// Inside an intro, a recap or the credits: what a click does now, drawn like a focused button.
    private func skipPill(_ skip: SkipOffer) -> some View {
        Text(skip.label)
            .font(.system(size: 28, weight: .semibold))
            .foregroundStyle(.black)
            .padding(.horizontal, 32).frame(height: 66)
            .background(.white.opacity(0.9), in: Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.trailing, 80)
            .padding(.bottom, 230)
            .allowsHitTesting(false)
    }

    // MARK: Remote

    private func handle(_ command: RemoteCommand) {
        switch command {
        case .select, .playPause:
            if let scrub {
                commit(scrub.target)
            } else if command == .select, player.skip != nil {
                // Inside an intro, a recap or the credits a click skips it (the pill says so).
                player.skipSegment()
            } else {
                player.togglePlayPause()
            }
            showTransport()
        case .left, .right:
            let seconds: Double = command == .left ? -10 : 30
            if let current = scrub {
                // While scrubbing, a click nudges the target instead of jumping the film.
                scrub?.target = min(max(0, current.target + seconds), player.duration)
            } else {
                player.skip(by: seconds)
            }
            showTransport()
        case .up:
            showTransport()
        case .previousChapter, .nextChapter:
            player.jumpChapter(forward: command == .nextChapter)
            showTransport()
        case .down:
            openPanel(.subtitles)
        case .menu:
            if scrub != nil {
                scrub = nil
                holdScrubs = false
                showTransport()
            } else {
                onClose()
            }
        case .panBegan:
            let start = scrub?.target ?? player.currentTime
            scrub = (start, start)
            showTransport()
        case .panChanged(let fraction):
            guard let start = scrub?.start else { return }
            scrub?.target = SwipeScrub.target(start: start, fraction: fraction, duration: player.duration)
            showTransport()
        case .panEnded:
            // The next swipe carries on from here; a click commits, Back cancels.
            if let target = scrub?.target { scrub = (target, target) }
        case .holdMoved(let seconds):
            // An arrow held down moves through the film, and letting go plays from there. With a swipe's scrub
            // already up, it only moves that scrub's target: a click commits it, as before.
            guard player.duration > 0 else { return }
            if scrub == nil {
                scrub = (player.currentTime, player.currentTime)
                holdScrubs = true
            }
            if let current = scrub { scrub?.target = min(max(0, current.target + seconds), player.duration) }
            showTransport()
        case .holdEnded:
            if holdScrubs, let target = scrub?.target { commit(target) }
            holdScrubs = false
            showTransport()
        }
    }

    private func commit(_ target: Double) {
        scrub = nil
        holdScrubs = false
        Task { await player.seek(to: target) }
    }

    private func showTransport() { transportUntil = Date().addingTimeInterval(4) }

    private func showsTransport(at date: Date) -> Bool {
        scrub != nil || panel != nil || date < transportUntil || player.status == .paused
    }

    private func openPanel(_ tab: PanelTab) {
        withAnimation(.easeOut(duration: 0.2)) { panel = tab }
        focus = tab
    }

    private func closePanel() {
        withAnimation(.easeIn(duration: 0.2)) { panel = nil }
        focus = nil
    }

    // MARK: Transport

    /// What the remote does now, under the progress bar.
    private var hint: String {
        if scrub == nil { return "click ◀ −10 s · click ▶ +30 s · hold or swipe to scrub · ▼ subtitles, audio, quality" }
        return holdScrubs ? "let go to play from here" : "click to jump here · Back to cancel"
    }

    private var transport: some View {
        let time = scrub?.target ?? player.currentTime
        let duration = max(player.duration, 1)
        return VStack(spacing: 14) {
            Spacer()
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(player.item.map(ItemLabels.title) ?? "").font(.system(size: 30, weight: .semibold))
                    if let item = player.item {
                        Text(ItemLabels.playing(item, remaining: player.duration - time, speed: player.speed))
                            .font(.system(size: 22).monospacedDigit()).foregroundStyle(.white.opacity(0.75))
                    }
                }
                Spacer()
                if let label = player.qualityLabel {
                    Text(label).font(.system(size: 22)).foregroundStyle(.white.opacity(0.75))
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(BrowserStyle.accent).frame(width: geo.size.width * min(1, player.currentTime / duration))
                    if scrub != nil {
                        RoundedRectangle(cornerRadius: 2).fill(.white)
                            .frame(width: 4, height: 30)
                            .offset(x: geo.size.width * min(1, time / duration) - 2)
                    }
                }
                .frame(height: 10)
                .frame(maxHeight: .infinity)
            }
            .frame(height: 30)
            // Clear of the title and time above the bar.
            .scrubPreview(player.previews, at: scrub?.target, duration: player.duration, width: 400, gap: 110)
            HStack {
                Text(TimeFormat.clock(time))
                Spacer()
                Text(hint)
                    .foregroundStyle(.white.opacity(0.55))
                Spacer()
                Text("−" + TimeFormat.clock(max(0, player.duration - time)))
            }
            .font(.system(size: 24).monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, TVStyle.side)
        .padding(.bottom, 50)
        .background(alignment: .bottom) {
            LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom).frame(height: 360)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Panel

    private func panelView(_ tab: PanelTab) -> some View {
        VStack(spacing: 18) {
            HStack(spacing: 6) {
                ForEach(PanelTab.allCases.filter { $0 != .chapters || !player.chapters.isEmpty }) { item in
                    TVPill(title: item.rawValue, on: item == tab) { panel = item }
                        .focused($focus, equals: item)
                }
            }
            Group {
                switch tab {
                case .info: info
                case .subtitles: options(count: player.subtitleOptions.count + 1) { SubtitleMenuItems(player: player) }
                case .quality: options(count: player.qualityOptions.count) { QualityMenuItems(player: player) }
                case .audio: audio
                case .chapters: options(count: player.chapters.count) { ChapterMenuItems(player: player) }
                case .speed: options(count: PlaybackController.speeds.count) { SpeedMenuItems(player: player) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(26)
        .frame(width: 980)
        .background(Color(red: 0x26 / 255, green: 0x2b / 255, blue: 0x34 / 255).opacity(0.94), in: RoundedRectangle(cornerRadius: 28))
        .shadow(color: .black.opacity(0.6), radius: 40, y: 30)
        .padding(.top, 40)
        .frame(maxHeight: .infinity, alignment: .top)
        .onExitCommand(perform: closePanel)
        // Focus moves between tabs with left and right; choosing a tab shows it.
        .onChange(of: focus) { _, new in if let new, new != panel { panel = new } }
    }

    /// Two columns of choices; past nine rows (a Blu-ray remux has dozens of subtitles) they scroll,
    /// and focus moving down scrolls them.
    @ViewBuilder
    private func options<Content: View>(count: Int, @ViewBuilder _ content: () -> Content) -> some View {
        let grid = LazyVGrid(columns: [GridItem(.flexible(), spacing: 26), GridItem(.flexible())], alignment: .leading, spacing: 6) {
            content()
        }
        .font(.system(size: 25))
        if (count + 1) / 2 > 9 {
            ScrollView { grid.padding(.vertical, 8) }.frame(height: 600)
        } else {
            grid
        }
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let item = player.item {
                Text(item.displayName).font(.system(size: 30, weight: .semibold))
                Text(ItemLabels.facts(item)).font(.system(size: 22)).foregroundStyle(BrowserStyle.dim)
                if let overview = item.overview {
                    Text(overview).font(.system(size: 22)).lineLimit(3).foregroundStyle(BrowserStyle.dim)
                }
            }
            if let label = player.qualityLabel { Text(label).font(.system(size: 22)).foregroundStyle(BrowserStyle.muted) }
        }
        .foregroundStyle(BrowserStyle.text)
        .focusable() // so focus can come down from the tabs and Back still reaches the panel
    }

    private var audio: some View {
        options(count: player.audioOptions.count) { AudioMenuItems(player: player) }
    }
}

/// Switches the TV to the video's frame rate and dynamic range (when Match Content is on in the
/// Apple TV's settings) and waits for the HDMI resync, so the opening seconds aren't lost.
enum DisplayMatch {
    @MainActor static func apply(_ engine: PlaybackEngine) async {
        guard let manager = window?.avDisplayManager, let format = engine.videoFormatDescription else { return }
        manager.preferredDisplayCriteria = AVDisplayCriteria(refreshRate: Float(engine.frameRate ?? 0), formatDescription: format)
        let deadline = Date().addingTimeInterval(5)
        try? await Task.sleep(for: .milliseconds(150))
        while manager.isDisplayModeSwitchInProgress, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    @MainActor static func reset() { window?.avDisplayManager.preferredDisplayCriteria = nil }

    @MainActor private static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    }
}
