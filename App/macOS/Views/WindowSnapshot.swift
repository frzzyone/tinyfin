#if DEBUG
import AppKit

/// Writes a window's picture from inside the app. Materials come out flat, layout and text exact.
enum WindowSnapshot {
    @MainActor
    static func write(_ window: NSWindow?, to path: String) {
        guard let view = window?.contentView?.superview ?? window?.contentView,
              let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif
