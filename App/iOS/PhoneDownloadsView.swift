import JellyfinKit
import SwiftUI

/// Download, its progress, Downloaded, or Try again: a wide button on the detail sheet, an icon on
/// an episode row. Cancelling and deleting ask first.
struct DownloadControl: View {
    enum Style { case wide, icon }

    @Environment(AppModel.self) private var model
    let item: BaseItem
    var style: Style = .wide
    @State private var confirming = false

    private var downloads: Downloads { model.downloads }
    private var record: DownloadRecord? { downloads.record(item.id) }

    var body: some View {
        Group {
            if case .failed(let reason)? = record?.status, style == .wide {
                VStack(spacing: 6) {
                    Button(action: tap) { WideLabel(title: label) }.phoneAction()
                    Text(reason).scaledFont(size: 13).foregroundStyle(Color(red: 1, green: 0.54, blue: 0.5))
                        .multilineTextAlignment(.center)
                }
            } else if style == .wide {
                Button(action: tap) {
                    // Beside the ring the percentage says it; the whole of it doesn't fit half the page.
                    ZStack {
                        Text(" ").hidden()   // as in WideLabel
                        HStack(spacing: 8) { icon.imageScale(.small); Text(percent ?? label) }
                    }
                        .scaledFont(size: 16).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(BrowserStyle.text).frame(maxWidth: .infinity)
                }
                .phoneAction()
                .accessibilityLabel(label)
            } else {
                Button(action: tap) { icon.frame(width: 44, height: 44) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(label)
            }
        }
        .disabled(record == nil && (!downloads.isOnline || model.reachability.isOffline))
        .confirmationDialog(item.displayName, isPresented: $confirming, titleVisibility: .visible) {
            if record?.isDone == true {
                Button("Delete Download", role: .destructive) { downloads.delete(item.id) }
            } else {
                Button("Cancel Download", role: .destructive) { downloads.delete(item.id) }
            }
        }
    }

    private func tap() {
        switch record?.status {
        case nil: Task { await downloads.download(item) }
        case .failed?: Task { await downloads.tryAgain(item.id) }
        default: confirming = true
        }
    }

    private var percent: String? {
        guard let record, record.status == .downloading, !downloads.waitingForWiFi else { return nil }
        return "\(Int(downloads.fraction(record) * 100))%"
    }

    private var label: String {
        guard let record else { return "Download" }
        switch record.status {
        case .done: return "Downloaded"
        case .failed: return "Try Again"
        case .queued, .downloading:
            if downloads.waitingForWiFi { return "Waiting for Wi-Fi" }
            if record.status == .queued { return "Queued" }
            return "Downloading · \(percent ?? "")"
        }
    }

    @ViewBuilder private var icon: some View {
        switch record?.status {
        case nil:
            Image(systemName: "arrow.down.to.line").foregroundStyle(style == .wide ? BrowserStyle.accent : BrowserStyle.dim)
        case .done?:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(BrowserStyle.accent)
        case .failed?:
            Image(systemName: "exclamationmark.circle").foregroundStyle(Color(red: 1, green: 0.54, blue: 0.5))
        default:
            if downloads.waitingForWiFi {
                Image(systemName: "wifi").foregroundStyle(BrowserStyle.dim)
            } else {
                ProgressRing(fraction: record.map(downloads.fraction) ?? 0)
            }
        }
    }

    static func size(_ bytes: Int64) -> String {
        if bytes == 0 { return "0 GB" }   // not "Zero KB"
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// A ring filling with the download, a stop square in the middle (a tap offers Cancel).
struct ProgressRing: View {
    let fraction: Double

    var body: some View {
        ZStack {
            Circle().stroke(BrowserStyle.line, lineWidth: 2)
            Circle().trim(from: 0, to: fraction).stroke(BrowserStyle.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
            RoundedRectangle(cornerRadius: 1).fill(BrowserStyle.text).frame(width: 6, height: 6)
        }
        .frame(width: 18, height: 18)
        .animation(.linear(duration: 0.4), value: fraction)
    }
}

/// The Downloads tab: films, then series (opening to their episodes), readable with no connection.
struct PhoneDownloadsView: View {
    @Environment(AppModel.self) private var model
    let onPlay: (BaseItem, Bool) -> Void
    @State private var refreshing = false

    private var records: [DownloadRecord] { model.downloads.records }
    private var films: [DownloadRecord] { records.filter { $0.item.seriesId == nil } }
    /// One entry per series, in the order their first episode arrived.
    private var series: [(id: String, episodes: [DownloadRecord])] {
        var order: [String] = []
        var groups: [String: [DownloadRecord]] = [:]
        for record in records {
            guard let id = record.item.seriesId else { continue }
            if groups[id] == nil { order.append(id) }
            groups[id, default: []].append(record)
        }
        return order.map { ($0, groups[$0]!.sorted(by: Self.episodeOrder)) }
    }

    var body: some View {
        Group {
            if records.isEmpty {
                VStack(spacing: 0) {
                header.padding(.horizontal, PhoneStyle.side).padding(.top, 8)
                VStack(spacing: 12) {
                    Image(systemName: "arrow.down.to.line").font(.system(size: 44)).foregroundStyle(BrowserStyle.line)
                    Text("Nothing downloaded yet").scaledFont(size: 20, weight: .semibold)
                    Text("Tap Download on a film or an episode to watch it without a connection.")
                        .scaledFont(size: 15).foregroundStyle(BrowserStyle.dim)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 44)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // The car has its say with nothing downloaded too: pairing, and taking out of the car
                // what was deleted here.
                if model.car.state != .none {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Car").scaledFont(size: 13, weight: .semibold).foregroundStyle(BrowserStyle.muted)
                            .accessibilityAddTraits(.isHeader)
                        CarSection()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, PhoneStyle.side)
                    .padding(.bottom, 16)
                }
                }
            } else {
                List {
                    Section {
                    } header: {
                        header.listRowInsets(EdgeInsets(top: 0, leading: PhoneStyle.side, bottom: 0, trailing: PhoneStyle.side))
                    }
                    if !films.isEmpty {
                        Section {
                            ForEach(films) { record in
                                DownloadRow(record: record, title: record.item.displayName, onPlay: onPlay)
                            }
                            .onDelete { delete(films, $0) }
                        } header: { Text("Films") }
                        .listSectionSeparator(.hidden)
                    }
                    if !series.isEmpty {
                        Section {
                            ForEach(series, id: \.id) { group in
                                NavigationLink(value: group.id) {
                                    SeriesDownloadRow(episodes: group.episodes)
                                }
                                .listRowBackground(BrowserStyle.ground)
                            }
                            .onDelete { offsets in
                                for offset in offsets { series[offset].episodes.forEach { model.downloads.delete($0.id) } }
                            }
                        } header: { Text("Series") }
                        .listSectionSeparator(.hidden)
                    }
                    if model.car.state != .none {
                        Section { CarSection() } header: { Text("Car") }.listSectionSeparator(.hidden)
                    }
                }
                .listStyle(.grouped)   // the rows line up with the page's title
                .scrollContentBackground(.hidden)
                .navigationDestination(for: String.self) { seriesId in
                    PhoneDownloadedSeriesView(seriesId: seriesId, onPlay: onPlay)
                }
            }
        }
        .background(BrowserStyle.ground)
        .navigationTitle("Downloads")   // the back button's label on a series
        // Inline: a large title, even hidden, made the list snap to "title shown" near the top.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
    }

    /// "Downloads" with the refresh on the same line, and what the downloads take under it.
    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Downloads").scaledFont(size: 34, weight: .bold).foregroundStyle(BrowserStyle.text)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                // Refresh: failed downloads try again, the server's picks are checked, and the
                // car is brought in step.
                Button {
                    Task {
                        refreshing = true
                        await model.downloads.tryAgainFailed()
                        await model.downloads.sync()
                        if model.car.isPaired { await model.car.sync(interactive: true) }
                        refreshing = false
                    }
                } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(BrowserStyle.accent).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .disabled(refreshing)
                .opacity(refreshing ? 0.4 : 1)
                .accessibilityLabel("Refresh")
            }
            // What the downloads take, against what Downloads for you may fill.
            Text("\(DownloadControl.size(used ?? 0)) / \(DownloadControl.size(DownloadPlanner.budget))")
                .scaledFont(size: 13).foregroundStyle(BrowserStyle.muted)
        }
        .textCase(nil)
    }

    /// Space the finished downloads take; nil until one is.
    private var used: Int64? {
        let done = records.filter(\.isDone)
        return done.isEmpty ? nil : done.reduce(0) { $0 + $1.receivedBytes }
    }

    private func delete(_ list: [DownloadRecord], _ offsets: IndexSet) {
        for offset in offsets { model.downloads.delete(list[offset].id) }
    }

    static func episodeOrder(_ a: DownloadRecord, _ b: DownloadRecord) -> Bool {
        (a.item.parentIndexNumber ?? 0, a.item.indexNumber ?? 0) < (b.item.parentIndexNumber ?? 0, b.item.indexNumber ?? 0)
    }
}

/// A series' downloaded episodes.
struct PhoneDownloadedSeriesView: View {
    @Environment(AppModel.self) private var model
    let seriesId: String
    let onPlay: (BaseItem, Bool) -> Void

    private var episodes: [DownloadRecord] {
        model.downloads.records.filter { $0.item.seriesId == seriesId }.sorted(by: PhoneDownloadsView.episodeOrder)
    }

    var body: some View {
        List {
            ForEach(episodes) { record in
                DownloadRow(record: record, title: [record.item.indexNumber.map { "\($0)." }, record.item.displayName].compactMap { $0 }.joined(separator: " "),
                            onPlay: onPlay)
            }
            .onDelete { offsets in
                let list = episodes
                for offset in offsets { model.downloads.delete(list[offset].id) }
            }
            Section {
            } footer: {
                Text("When you finish an episode it is deleted, and the next one downloads on Wi-Fi.")
                    .scaledFont(size: 12.5).foregroundStyle(BrowserStyle.muted)
            }
        }
        .listStyle(.grouped)   // the rows line up with the page's title
        .scrollContentBackground(.hidden)
        .background(BrowserStyle.ground)
        .navigationTitle(episodes.first?.item.seriesName ?? "Series")
    }
}

/// A download in a list: poster, title, what it is or how far along, and "Downloaded for you".
/// A finished one plays on a tap; a failed one shows why, and a tap tries it again.
struct DownloadRow: View {
    @Environment(AppModel.self) private var model
    let record: DownloadRecord
    let title: String
    let onPlay: (BaseItem, Bool) -> Void

    var body: some View {
        Button {
            if record.isDone { onPlay(record.item, true) }
            if case .failed = record.status { Task { await model.downloads.tryAgain(record.id) } }
        } label: {
            HStack(spacing: 12) {
                DownloadPoster(record: record)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).scaledFont(size: 16, weight: .semibold).foregroundStyle(BrowserStyle.text).lineLimit(2)
                    Text(DownloadRow.detail(record, model.downloads)).scaledFont(size: 13).foregroundStyle(BrowserStyle.muted)
                    if record.isDone, let pct = record.item.userData?.playedPercentage, pct > 0 {
                        ProgressLine(fraction: pct / 100).clipShape(Capsule()).padding(.top, 3)
                    }
                    if record.kind == .forYou {
                        Text("Downloaded for you").scaledFont(size: 12.5).foregroundStyle(BrowserStyle.accent)
                    }
                    if let car = model.car.titleState(record) { CarTitleLine(state: car) }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(BrowserStyle.ground)
    }

    @MainActor static func detail(_ record: DownloadRecord, _ downloads: Downloads) -> String {
        switch record.status {
        case .done:
            return [record.item.runtimeMinutes.map(ItemLabels.minutes), DownloadControl.size(record.receivedBytes)]
                .compactMap { $0 }.joined(separator: " · ")
        case .failed(let reason): return reason
        case .queued, .downloading:
            if downloads.waitingForWiFi { return "Waiting for Wi-Fi" }
            if record.status == .queued { return "Queued" }
            return "Downloading · \(Int(downloads.fraction(record) * 100))% of \(DownloadControl.size(record.expectedBytes))"
        }
    }
}

struct SeriesDownloadRow: View {
    @Environment(AppModel.self) private var model
    let episodes: [DownloadRecord]

    var body: some View {
        HStack(spacing: 12) {
            DownloadPoster(record: episodes[0])
            VStack(alignment: .leading, spacing: 3) {
                Text(episodes[0].item.seriesName ?? "").scaledFont(size: 16, weight: .semibold).foregroundStyle(BrowserStyle.text)
                Text(summary).scaledFont(size: 13).foregroundStyle(BrowserStyle.muted)
                if episodes.allSatisfy({ $0.kind == .forYou }) {
                    Text("Downloaded for you").scaledFont(size: 12.5).foregroundStyle(BrowserStyle.accent)
                }
            }
        }
    }

    private var summary: String {
        if episodes.count == 1 {
            let only = episodes[0]
            return only.isDone ? [only.item.episodeLabel?.replacingOccurrences(of: " · ", with: " "), DownloadControl.size(only.receivedBytes)].compactMap { $0 }.joined(separator: " · ")
                : DownloadRow.detail(only, model.downloads)
        }
        let bytes = episodes.reduce(Int64(0)) { $0 + ($1.isDone ? $1.receivedBytes : $1.expectedBytes) }
        return "\(episodes.count) episodes · \(DownloadControl.size(bytes))"
    }
}

/// The poster saved with the download (the series' for an episode).
struct DownloadPoster: View {
    @Environment(AppModel.self) private var model
    let record: DownloadRecord

    var body: some View {
        let url = model.downloads.store.file(record.id, LocalPlaybackService.posterFile)
        let _ = model.downloads.postersArrived
        Artwork(url: FileManager.default.fileExists(atPath: url.path) ? url : nil, title: "", toneID: record.item.seriesId ?? record.id)
            .frame(width: 56, height: 84)
            .clipShape(RoundedRectangle(cornerRadius: BrowserStyle.corner))
    }
}

/// Home while the server can't be reached: what the page is showing, and Try again.
struct PhoneOfflineNote: View {
    let server: String
    let onRetry: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "wifi.slash").foregroundStyle(BrowserStyle.dim).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text("You're offline").scaledFont(size: 15, weight: .semibold).foregroundStyle(BrowserStyle.text)
                Text("Can't reach \(server). Showing what this iPhone last loaded; downloads play as usual.")
                    .scaledFont(size: 13).foregroundStyle(BrowserStyle.dim)
                Button(action: onRetry) { Text("Try Again").scaledFont(size: 15) }
                    .buttonStyle(.bordered).tint(.white).foregroundStyle(BrowserStyle.text).buttonBorderShape(.capsule)
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(BrowserStyle.raised, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, PhoneStyle.side)
    }
}

/// Where a download is with the car: In car, Sending, or waiting.
struct CarTitleLine: View {
    let state: CarSyncModel.TitleState

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
            Text(text)
        }
        .scaledFont(size: 12.5)
        .foregroundStyle(color)
        .accessibilityElement(children: .combine)
    }

    private var text: String {
        switch state {
        case .inCar: return "In car"
        case let .sending(fraction, rate):
            let speed = rate.map { " · " + ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) + "/s" } ?? ""
            return "Sending to car · \(Int(fraction * 100))%" + speed
        case .queued: return "Queued for car"
        case .waitingForCar: return "Waiting for car"
        case .waitingForSpace: return "Waiting for space in the car"
        case .couldntSend(let reason): return "Not in car: \(reason)"
        }
    }

    private var icon: String {
        switch state {
        case .inCar: return "car.fill"
        case .sending: return "arrow.up.circle"
        case .couldntSend: return "exclamationmark.circle"
        default: return "car"
        }
    }

    private var color: Color {
        switch state {
        case .inCar, .sending: return BrowserStyle.accent
        case .couldntSend: return Color(red: 1, green: 0.54, blue: 0.5)
        default: return BrowserStyle.muted
        }
    }
}

/// The car box at the top of Downloads: pairing, how the last sync went, and the questions only
/// the user can answer (another account's titles in the car, a large removal).
struct CarSection: View {
    @Environment(AppModel.self) private var model
    @State private var code = ""
    @State private var confirmingReplace = false

    private var car: CarSyncModel { model.car }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch car.state {
            case .none:
                EmptyView()
            case .searching:
                CarStatusView(headline: car.busyHeadline, detail: CarStatusView.waitingDetail, busy: true)
            case .syncing:
                CarStatusView(headline: car.busyHeadline, detail: free, busy: true, progress: car.sendingProgress)
            case .waitingForCar:
                CarStatusView(headline: "Waiting for the car", detail: CarStatusView.waitingDetail)
            case .ready:
                CarStatusView(headline: car.readyHeadline, detail: free, progress: car.sendingProgress)
            case .full:
                CarStatusView(headline: "Car box is full", detail: free)
            case .failed(let reason):
                CarStatusView(headline: reason) { Task { await car.sync(interactive: true) } }
            case let .needsPairing(pairing, problem):
                if pairing {
                    line("Enter the code shown on the car screen")
                    HStack {
                        TextField("6-digit code", text: $code)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .scaledFont(size: 17)
                            .foregroundStyle(BrowserStyle.text)
                        button("Pair") { Task { await car.pair(code: code); code = "" } }
                            .disabled(code.count != 6)
                    }
                } else {
                    line("Found your car's media box", detail: "Pair once to keep your downloads in the car.")
                    button("Pair with the car") { Task { await car.startPairing() } }
                }
                if let problem { Text(problem).scaledFont(size: 13).foregroundStyle(Color(red: 1, green: 0.54, blue: 0.5)) }
            case .anotherAccount:
                line("The car holds another account's titles", detail: "Replace them with this account's downloads, or sign in to that account.")
                button("Replace") { confirmingReplace = true }
            case let .confirmRemoval(count, total):
                line("This would remove \(count) of the \(total) titles in the car",
                     detail: "They're no longer downloaded on this iPhone.")
                button("Remove from car") { Task { await car.sync(interactive: true, confirmRemoval: true) } }
            }
            if car.isPaired {
                Text("To sync without opening Tinyfin: Shortcuts → Automation → CarPlay connects → Wait 45 s → Sync to Car.")
                    .scaledFont(size: 12).foregroundStyle(BrowserStyle.muted)
            }
            if let box = car.boxLine {
                Text(box).scaledFont(size: 12).foregroundStyle(BrowserStyle.muted)
            }
            if let answer = car.lastAnswer {
                Text("Last answer from the car: \(answer.text) · \(answer.at.formatted(date: .omitted, time: .shortened))")
                    .scaledFont(size: 12).foregroundStyle(BrowserStyle.muted)
            } else if car.isPaired {
                // Last, and its line is kept, so the first answer moves nothing.
                Text(" ").scaledFont(size: 12).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .listRowBackground(BrowserStyle.ground)
        .confirmationDialog("Replace the car's titles?", isPresented: $confirmingReplace, titleVisibility: .visible) {
            Button("Replace", role: .destructive) { Task { await car.sync(interactive: true, replace: true) } }
        } message: {
            Text("Everything in the car is removed, and this account's downloads are sent instead.")
        }
    }

    private var free: String? {
        car.freeBytes.map { "\(DownloadControl.size($0)) free in the car" }
    }

    private func line(_ text: String, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(text).scaledFont(size: 15, weight: .semibold).foregroundStyle(BrowserStyle.text)
            if let detail { Text(detail).scaledFont(size: 13).foregroundStyle(BrowserStyle.dim) }
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).scaledFont(size: 15) }
            .buttonStyle(.bordered).tint(.white).foregroundStyle(BrowserStyle.text).buttonBorderShape(.capsule)
    }
}
