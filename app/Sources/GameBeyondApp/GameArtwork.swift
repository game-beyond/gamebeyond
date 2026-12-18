import Foundation
import GameBeyondCore

/// Where a game's pictures come from: Steam's own cache for its games, the
/// runtime for a launcher title's icon, and Steam's store for the covers and
/// banners nothing on this Mac has.
extension GameBeyondModel {
    static let coverArtKey = "downloadCoverArt"

    func coverPath(for game: SteamGame) -> String? {
        covers[game.id] ?? storeCovers[game.id]
    }

    func bannerPath(for game: SteamGame) -> String? {
        banners[game.id] ?? storeBanners[game.id]
    }

    /// A game of your own's banner, for its page; a launcher is no game.
    var selectedBanner: String? {
        allGames.first { $0.environment == selected && $0.appID.isEmpty && $0.titleFolder == nil }
            .flatMap(bannerPath(for:))
    }

    /// Each launcher title's own icon rather than the launcher's star: the
    /// runtime reads it from the title's program, once per title (a failure
    /// a few times), and again only once the registry it was found in has
    /// changed.
    func requestTitleIcons(_ reading: LibraryReading) {
        for (environment, date) in reading.registryDates
        where titleIconRegistryDates[environment] != date {
            if titleIconRegistryDates[environment] != nil {
                titleIconRequests.forget(environment: environment)
            }
            titleIconRegistryDates[environment] = date
        }
        let environments = Dictionary((reading.allGames + (reading.details?.games ?? []))
            .map { ($0.id, $0.environment) }, uniquingKeysWith: { first, _ in first })
        let executable = manager
        for (id, program) in reading.titlePrograms {
            guard let environment = environments[id],
                  let number = titleIconRequests.start(id, program: program) else { continue }
            Task {
                let result = await CommandRunner.run(
                    executable, ["exe-icon", program], onProgress: nil,
                    environment: environment, timeout: ReadingBudget.command)
                let outcome = TitleIconRequests.Outcome(code: result.code, output: result.output)
                guard titleIconRequests.finish(id, number: number, outcome) else { return }
                if case .icon(let path) = outcome { titleIcons[id] = path } else { titleIcons[id] = nil }
            }
        }
    }

    /// Covers and banners from Steam's store for the games shown without
    /// one, once per game per session. With downloading off only what was
    /// kept before is looked at: the cache's gate turns away every request,
    /// those waiting for a turn included. A game on an unplugged disk is
    /// never asked about: it is not shown.
    func requestArt() {
        let offline = Set(clients.filter { $0.state == .offline }.map(\.id))
        for game in allGames + games
        where !artRequested.contains(game.id) && !offline.contains(game.environment) {
            artRequested.insert(game.id)
            let wanted = [covers[game.id] == nil ? StoreArt.Image.cover : nil,
                          banners[game.id] == nil ? .banner : nil].compactMap { $0 }
            guard !wanted.isEmpty else { continue }
            Task {
                let found = await StoreArtCache.shared.art(
                    appID: game.appID, name: game.name, wanted: wanted)
                if let cover = found[.cover] { storeCovers[game.id] = cover }
                if let banner = found[.banner] { storeBanners[game.id] = banner }
            }
        }
    }
}

/// Store art kept on disk in the data folder (`Covers/`), so each game is
/// asked about once: images by app id, and what a name search found, a miss
/// included, retried after a week. Requests are few at a time, time out
/// quickly and fail silently: a cover is never worth a wait or a warning.
actor StoreArtCache {
    static let shared = StoreArtCache(folder: WrapperLocation.dataRoot() + "/Covers")

    private let folder: String
    private let session: URLSession
    private static let parallel = 3
    /// Closed while downloading is off; see `requestArt`.
    nonisolated let downloads = RequestGate(limit: parallel)

    init(folder: String) {
        self.folder = folder
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 30
        configuration.httpMaximumConnectionsPerHost = Self.parallel
        session = URLSession(configuration: configuration)
    }

    /// The wanted images found for a game, kept or downloaded. A Steam game
    /// has its app id; any other is looked up by name.
    func art(appID: String, name: String,
             wanted: [StoreArt.Image]) async -> [StoreArt.Image: String] {
        let id = appID.isEmpty ? await lookUp(name) : appID
        guard let id else { return [:] }
        var found: [StoreArt.Image: String] = [:]
        for image in wanted {
            found[image] = await self.image(image, appID: id)
        }
        return found
    }

    private func lookUp(_ name: String) async -> String? {
        guard let key = StoreArt.key(forName: name) else { return nil }
        let record = folder + "/search-" + key + ".txt"
        switch await Self.kept(record) {
        case .found(let text) where !text.isEmpty: return text
        case .found, .missed(retry: false): return nil
        case .missed(retry: true), .none: break
        }
        guard let url = StoreArt.searchURL(for: name),
              let (data, status) = await download(url), status == 200 else { return nil }
        let id = StoreArt.match(for: name, in: StoreArt.items(inSearch: data))
        await keep(Data((id ?? "").utf8), at: record)
        return id
    }

    private func image(_ image: StoreArt.Image, appID: String) async -> String? {
        let path = folder + "/" + appID + "-" + image.rawValue
        let miss = path + ".none"
        if case .found = await Self.kept(path) { return path }
        if case .missed(retry: false) = await Self.kept(miss) { return nil }
        guard let url = StoreArt.imageURL(appID: appID, image),
              var (data, status) = await download(url) else { return nil }
        if status == 404 {
            // A newer game: the store says where its images are.
            guard let assets = StoreArt.assetsURL(appID: appID),
                  let (answer, answered) = await download(assets), answered == 200
            else { return nil }
            guard let moved = StoreArt.imageURL(image, inAssets: answer) else {
                await keep(Data(), at: miss)
                return nil
            }
            guard let again = await download(moved) else { return nil }
            (data, status) = again
            if status == 404 {
                await keep(Data(), at: miss)
                return nil
            }
        }
        guard status == 200, !data.isEmpty else { return nil }
        await keep(data, at: path)
        return path
    }

    private enum Kept {
        case none
        case found(String)
        /// An empty record of a miss, and whether it is old enough to ask again.
        case missed(retry: Bool)
    }

    private static func kept(_ path: String) async -> Kept {
        await BlockingWork.value {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else {
                return .none
            }
            let size = attributes[.size] as? Int ?? 0
            if path.hasSuffix(".none") || (path.hasSuffix(".txt") && size == 0) {
                let date = attributes[.modificationDate] as? Date ?? .distantPast
                return .missed(retry: StoreArt.shouldRetry(missRecordedAt: date))
            }
            let text = path.hasSuffix(".txt")
                ? (try? String(contentsOfFile: path, encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                : ""
            return .found(text)
        }
    }

    private func keep(_ data: Data, at path: String) async {
        let folder = folder
        await BlockingWork.value {
            try? FileManager.default.createDirectory(atPath: folder,
                                                     withIntermediateDirectories: true)
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    /// Nil on any failure to get an answer, which is then not remembered:
    /// being offline, or downloading off, is no miss.
    private func download(_ url: URL) async -> (Data, Int)? {
        guard await downloads.enter() else { return nil }
        defer { downloads.leave() }
        guard let (data, response) = try? await session.data(from: url),
              let status = (response as? HTTPURLResponse)?.statusCode else { return nil }
        return (data, status)
    }
}
