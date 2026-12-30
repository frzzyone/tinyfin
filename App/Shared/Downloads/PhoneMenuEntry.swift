import JellyfinKit

/// What touching and holding a title offers on the iPhone, in order.
enum PhoneMenuEntry: Equatable {
    case resume, play, startOver, open, goToSeries
    case markWatched, markUnwatched
    case download, tryAgain, cancelDownload, deleteDownload

    /// `inSeries`: the series whose page is showing, which needs no way to itself. Offline, only a
    /// download plays, nothing can be marked or downloaded, and there are no links, as in the sheet.
    static func entries(for item: BaseItem, download: DownloadRecord?, offline: Bool, inSeries: String? = nil) -> [[PhoneMenuEntry]] {
        var groups: [[PhoneMenuEntry]] = []
        let playable = item.type?.isPlayable == true
        if !playable {
            groups.append([.open])
        } else if !offline || download?.isDone == true {
            groups.append(item.resumePositionSeconds != nil ? [.resume, .startOver] : [.play])
        }
        if !offline, item.type == .episode, let series = item.seriesId, series != inSeries { groups.append([.goToSeries]) }
        var state: [PhoneMenuEntry] = []
        if !offline { state.append(item.userData?.played == true ? .markUnwatched : .markWatched) }
        if playable {
            switch download?.status {
            case nil: if !offline { state.append(.download) }
            case .done?: state.append(.deleteDownload)
            case .failed?: state += offline ? [.cancelDownload] : [.tryAgain, .cancelDownload]
            case .queued?, .downloading?: state.append(.cancelDownload)
            }
        }
        if !state.isEmpty { groups.append(state) }
        return groups
    }
}
