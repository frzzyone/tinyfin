import Foundation
import JellyfinKit

/// Marking a title watched or unwatched: the screen changes at once with our own guess, the server
/// is asked after, and a refusal goes back to the title as it was when pressed.
@MainActor
final class Marker {
    /// Puts a title on screen as given (its cards, the open sheet). Called at once with our own guess,
    /// and again with the server's answer, or with the title as it was when the server refuses.
    var show: (BaseItem) -> Void = { _ in }

    /// What a title looks like once marked, before the server has said so.
    nonisolated static func marked(_ item: BaseItem, played: Bool) -> BaseItem {
        var item = item
        var data = item.userData ?? UserItemData()
        data.played = played
        data.playbackPositionTicks = 0
        data.playedPercentage = nil
        if played {
            if data.unplayedItemCount != nil { data.unplayedItemCount = 0 }
        } else {
            data.unplayedItemCount = nil
        }
        item.userData = data
        return item
    }

    /// The newest press per item id: an older press's answer must not overwrite a newer one's.
    private var newest: [String: Int] = [:]
    private var nextNumber = 0
    /// The mark asked for last, the way `TitleActions.run` keeps its queue: each press waits for the
    /// one before it to finish, so marks reach the server one at a time, in the order pressed.
    private var last: Task<Void, Never>?

    /// Shows the title as marked at once, then asks the server. Returns the title with the server's
    /// answer. Throws what the server call threw, after showing the title as it was.
    func mark(_ item: BaseItem, played: Bool,
              on server: @escaping @MainActor (_ itemId: String, _ played: Bool) async throws -> UserItemData) async throws -> BaseItem {
        show(Self.marked(item, played: played))
        nextNumber += 1
        let number = nextNumber
        newest[item.id] = number
        let before = last
        let box = Box()
        let task = Task {
            await before?.value
            do {
                let data = try await server(item.id, played)
                var result = item
                result.userData = data
                if !played { result.userData?.playbackPositionTicks = 0 }
                if newest[item.id] == number { show(result) }
                box.result = .success(result)
            } catch {
                if newest[item.id] == number { show(item) }
                box.result = .failure(error)
            }
        }
        last = task
        await task.value
        switch box.result! {
        case .success(let result): return result
        case .failure(let error): throw error
        }
    }

    /// One press's answer, kept for the caller waiting on it.
    private final class Box {
        var result: Result<BaseItem, Error>?
    }
}