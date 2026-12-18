import Foundation

/// A file on the phone, as it will be called in the car.
public struct CarLocalFile: Equatable, Sendable {
    public var name: String
    public var size: Int64
    public var url: URL

    public init(name: String, size: Int64, url: URL) {
        self.name = name
        self.size = size
        self.url = url
    }
}

/// A finished download as the car sees it. `rank` orders sending, lower first (the phone sets it:
/// titles in progress, then next episodes, then the newest downloads).
public struct CarTitle: Equatable, Sendable {
    public var item: CarCatalogItem
    public var video: CarLocalFile
    public var subtitles: [CarLocalFile]
    public var poster: CarLocalFile?
    public var rank: Int

    public init(item: CarCatalogItem, video: CarLocalFile, subtitles: [CarLocalFile] = [], poster: CarLocalFile? = nil, rank: Int) {
        self.item = item
        self.video = video
        self.subtitles = subtitles
        self.poster = poster
        self.rank = rank
    }

    public var itemId: String { item.itemId }
}

/// The server and user whose downloads fill a car.
public struct CarAccount: Codable, Equatable, Sendable {
    public var serverId: String
    public var userId: String

    public init(serverId: String, userId: String) {
        self.serverId = serverId
        self.userId = userId
    }
}

/// A file to PUT.
public struct CarUpload: Equatable, Sendable {
    public var itemId: String
    public var path: String
    public var file: CarLocalFile
    /// Bytes the box already holds from an earlier try: the upload resumes there.
    public var offset: Int64 = 0

    /// The box takes one large upload at a time (a newer one aborts the older): these go one by one.
    public static let largeBytes: Int64 = 16 << 20
    public var isLarge: Bool { file.size >= Self.largeBytes }
}

/// What one sync does, worked out from both sides' state. Pure, so every rule is tested.
public struct CarPlan: Equatable, Sendable {
    public enum Stop: Equatable, Sendable {
        /// The car was filled by another server or user: change nothing, offer Replace.
        case accountMismatch(CarAccount)
        /// The sync would remove `count` of the car's `total` titles: ask first.
        case confirmRemoval(count: Int, total: Int)
    }

    public var stop: Stop?
    public var catalog: CarCatalog
    /// Paths to DELETE, before anything is sent.
    public var deletes: [String]
    /// Removals the car has carried out (no file of theirs is left, and none is being deleted now
    /// by a path that is playing): the phone can forget them.
    public var settledRemovals: Set<String>
    /// Everything to send, in order: title by title (a title tapped Play on the car first), each
    /// title's poster and subtitles just before its video.
    public var uploads: [CarUpload]
    /// Titles not in the car that don't fit yet.
    public var waitingForSpace: [String]
    /// The first title tapped Play on the car that isn't complete there.
    public var wantNow: String?

    public struct Input: Sendable {
        public var titles: [CarTitle]
        public var carFiles: [CarFile]
        /// Large uploads the box kept from an earlier try (v1.2), to resume.
        public var partials: [CarPartialFile] = []
        public var info: CarInfo
        /// Item ids the phone removed (deleted, or rotated out) not yet confirmed gone from the car.
        public var removals: Set<String>
        public var wants: [String]
        /// Paths already in the background sessions, with the bytes they will still add.
        public var queued: [String: Int64]
        public var account: CarAccount
        /// Who filled this car last; nil when this phone never synced it.
        public var carAccount: CarAccount?
        /// The user agreed to a large removal, or chose Replace (which also removes every title the
        /// phone doesn't hold and ignores the account check).
        public var removalConfirmed = false
        public var replace = false

        public init(titles: [CarTitle], carFiles: [CarFile], partials: [CarPartialFile] = [], info: CarInfo,
                    removals: Set<String> = [], wants: [String] = [], queued: [String: Int64] = [:], account: CarAccount,
                    carAccount: CarAccount? = nil, removalConfirmed: Bool = false, replace: Bool = false) {
            self.titles = titles
            self.carFiles = carFiles
            self.partials = partials
            self.info = info
            self.removals = removals
            self.wants = wants
            self.queued = queued
            self.account = account
            self.carAccount = carAccount
            self.removalConfirmed = removalConfirmed
            self.replace = replace
        }
    }

    public static func make(_ input: Input) -> CarPlan {
        let catalog = CarCatalog(serverId: input.account.serverId, userId: input.account.userId,
                                 items: input.titles.map(\.item))
        var plan = CarPlan(stop: nil, catalog: catalog, deletes: [], settledRemovals: [], uploads: [],
                           waitingForSpace: [], wantNow: nil)
        if !input.replace, let carAccount = input.carAccount, carAccount != input.account {
            plan.stop = .accountMismatch(carAccount)
            return plan
        }

        let onPhone = Set(input.titles.map(\.itemId))
        let carByPath = Dictionary(input.carFiles.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let partials = Dictionary(input.partials.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let carByItem = Dictionary(grouping: input.carFiles, by: \.itemId)

        // Removals: titles the phone removed (or, on Replace, everything it doesn't hold), and files
        // of a title the car keeps that the title no longer has (a renamed subtitle, a new extension).
        let removed = input.replace ? Set(carByItem.keys).subtracting(onPhone) : input.removals.subtracting(onPhone)
        var deletes: [CarFile] = removed.sorted().flatMap { carByItem[$0] ?? [] }
        for title in input.titles {
            let expected = Set(([title.video] + title.subtitles + (title.poster.map { [$0] } ?? [])).map(\.name))
            deletes += (carByItem[title.itemId] ?? []).filter { !expected.contains(String($0.path.dropFirst(title.itemId.count + 1))) }
        }
        deletes.removeAll(where: \.playing)   // removed at a later sync
        // A removal is settled once the car holds nothing of it (the coordinator also forgets one
        // whose DELETEs all succeeded), or when the title is back on the phone.
        plan.settledRemovals = input.removals.filter { carByItem[$0] == nil }.union(input.removals.intersection(onPhone))

        let titlesInCar = Set(input.carFiles.map(\.itemId))
        let titlesRemoved = Set(deletes.map(\.itemId)).intersection(removed)
        if !input.removalConfirmed, !input.replace, !titlesRemoved.isEmpty, titlesRemoved.count * 2 > titlesInCar.count {
            plan.stop = .confirmRemoval(count: titlesRemoved.count, total: titlesInCar.count)
            plan.settledRemovals = []
            return plan
        }
        plan.deletes = deletes.map(\.path)

        // Sending order: wants (newest first), then rank (smaller video first if ranks are equal).
        let wantOrder = Dictionary(input.wants.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let ordered = input.titles.sorted {
            switch (wantOrder[$0.itemId], wantOrder[$1.itemId]) {
            case let (a?, b?): return a < b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return ($0.rank, $0.video.size, $0.itemId) < ($1.rank, $1.video.size, $1.itemId)
            }
        }

        func missing(_ itemId: String, _ file: CarLocalFile) -> CarUpload? {
            guard let path = CarNames.path(itemId: itemId, name: file.name) else { return nil }
            if carByPath[path]?.size == file.size { return nil }
            var upload = CarUpload(itemId: itemId, path: path, file: file)
            if let partial = partials[path], partial.total == file.size, partial.received > 0, partial.received < file.size {
                upload.offset = partial.received
            }
            return upload
        }

        // Only what fits; the first title that doesn't stops the list, so nothing jumps ahead of it.
        var available = input.info.freeBytes - input.info.reserveBytes
            + deletes.reduce(0) { $0 + $1.size } - input.queued.values.reduce(0, +)
        var blocked = false
        for title in ordered {
            let files = (title.poster.map { [$0] } ?? []) + title.subtitles + [title.video]
            let missingFiles = files.compactMap { missing(title.itemId, $0) }
            guard !missingFiles.isEmpty else { continue }
            if plan.wantNow == nil, wantOrder[title.itemId] != nil,
               missingFiles.contains(where: { $0.file == title.video }) { plan.wantNow = title.itemId }
            let toSend = missingFiles.filter { input.queued[$0.path] == nil }
            guard !toSend.isEmpty else { continue }
            let bytes = toSend.reduce(0) { $0 + $1.file.size - $1.offset }
            if blocked || bytes > available {
                blocked = true
                plan.waitingForSpace.append(title.itemId)
                continue
            }
            plan.uploads += toSend
            available -= bytes
        }
        return plan
    }
}
