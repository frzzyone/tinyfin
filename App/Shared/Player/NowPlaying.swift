import JellyfinKit
import MediaPlayer
#if os(macOS)
import AppKit
private typealias PlatformImage = NSImage
#else
import UIKit
private typealias PlatformImage = UIImage
#endif

/// Publishes the current item to Now Playing and handles system media controls
/// (media keys, Control Center, headphones).
@MainActor
final class NowPlayingPublisher {
    private weak var controller: PlaybackController?
    private var info: [String: Any] = [:]
    private var commandsInstalled = false
    /// The poster being fetched: one still on its way for the last title must not land on the next.
    private var artwork: Task<Void, Never>?

    func begin(controller: PlaybackController, item: BaseItem, artworkURL: URL?) {
        artwork?.cancel()
        self.controller = controller
        info = [
            MPMediaItemPropertyTitle: item.displayName,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        if let series = item.seriesName {
            info[MPMediaItemPropertyArtist] = series
            info[MPMediaItemPropertyAlbumTitle] = item.episodeLabel ?? series
        }
        installCommands()
        update()
        if let artworkURL {
            artwork = Task {
                guard let (data, _) = try? await URLSession.shared.data(from: artworkURL),
                      let image = PlatformImage(data: data), !Task.isCancelled else { return }
                info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                update()
            }
        }
    }

    func update() {
        // Nothing begun: a speed reset for the next title is not a reason to publish the last one again.
        guard let controller, controller.item != nil, !info.isEmpty else { return }
        info[MPMediaItemPropertyPlaybackDuration] = controller.duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = controller.position
        // The system moves its own progress bar at this rate between updates: at 1 while the film runs at 2
        // it fell a minute behind every minute.
        info[MPNowPlayingInfoPropertyPlaybackRate] = controller.isPlaying ? Double(controller.speed) : 0.0
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = controller.isPlaying ? .playing : .paused
    }

    func end() {
        artwork?.cancel()
        info = [:]
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
    }

    private func installCommands() {
        guard !commandsInstalled else { return }
        commandsInstalled = true
        let commands = MPRemoteCommandCenter.shared()
        // Remote commands are delivered on the main thread.
        commands.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.run { $0.play() } ?? .commandFailed }
        }
        commands.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.run { $0.pause() } ?? .commandFailed }
        }
        commands.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.run { $0.togglePlayPause() } ?? .commandFailed }
        }
        commands.skipForwardCommand.preferredIntervals = [30]
        commands.skipForwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.run { $0.skip(by: 30) } ?? .commandFailed }
        }
        commands.skipBackwardCommand.preferredIntervals = [10]
        commands.skipBackwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.run { $0.skip(by: -10) } ?? .commandFailed }
        }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else {
                return .commandFailed
            }
            return MainActor.assumeIsolated {
                self?.run { controller in Task { await controller.seek(to: position) } } ?? .commandFailed
            }
        }
    }

    private func run(_ action: (PlaybackController) -> Void) -> MPRemoteCommandHandlerStatus {
        guard let controller, controller.item != nil else { return .noActionableNowPlayingItem }
        action(controller)
        update()
        return .success
    }
}
