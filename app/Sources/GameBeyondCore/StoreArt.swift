import Foundation

/// Cover art from Steam's public store, for games with none of their own:
/// a search by name gives an app id, and the store's image server has that
/// app's portrait cover and wide banner. No key or account is needed.
public enum StoreArt {
    public struct Item: Decodable, Equatable, Sendable {
        public let id: Int
        public let name: String
        public let type: String?

        public init(id: Int, name: String, type: String? = "app") {
            self.id = id
            self.name = name
            self.type = type
        }
    }

    public static func searchURL(for name: String) -> URL? {
        let term = name.replacingOccurrences(of: "™", with: "")
            .replacingOccurrences(of: "®", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty,
              let encoded = term.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        else { return nil }
        return URL(string: "https://store.steampowered.com/api/storesearch/?term=\(encoded)&cc=us&l=en")
    }

    public enum Image: String, CaseIterable, Sendable {
        case cover = "library_600x900.jpg"
        case banner = "library_hero.jpg"
    }

    public static func imageURL(appID: String, _ image: Image) -> URL? {
        guard !appID.isEmpty, appID.allSatisfy(\.isNumber) else { return nil }
        return URL(string: "https://cdn.cloudflare.steamstatic.com/steam/apps/\(appID)/\(image.rawValue)")
    }

    /// Where the store says an app's images are. Newer games keep them under
    /// a folder named by a hash, so the plain address above answers 404.
    public static func assetsURL(appID: String) -> URL? {
        guard !appID.isEmpty, appID.allSatisfy(\.isNumber) else { return nil }
        let input = #"{"ids":[{"appid":\#(appID)}],"context":{"country_code":"US"},"data_request":{"include_assets":true}}"#
        guard let encoded = input.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        else { return nil }
        return URL(string: "https://api.steampowered.com/IStoreBrowseService/GetItems/v1?input_json=\(encoded)")
    }

    /// An image's address from that answer; nil when it names none.
    public static func imageURL(_ image: Image, inAssets data: Data) -> URL? {
        struct Answer: Decodable {
            struct Response: Decodable { let store_items: [StoreItem]? }
            struct StoreItem: Decodable { let assets: Assets? }
            struct Assets: Decodable {
                let asset_url_format: String?
                let library_capsule: String?
                let library_hero: String?
            }
            let response: Response
        }
        guard let assets = (try? JSONDecoder().decode(Answer.self, from: data))?
                .response.store_items?.first?.assets,
              let format = assets.asset_url_format,
              let file = image == .cover ? assets.library_capsule : assets.library_hero, !file.isEmpty,
              format.contains("${FILENAME}"), !file.contains("..")
        else { return nil }
        return URL(string: "https://shared.akamai.steamstatic.com/store_item_assets/"
            + format.replacingOccurrences(of: "${FILENAME}", with: file))
    }

    /// The search's items; none when it is not the store's answer.
    public static func items(inSearch data: Data) -> [Item] {
        struct Search: Decodable { let items: [Item] }
        return (try? JSONDecoder().decode(Search.self, from: data))?.items ?? []
    }

    /// The app id of the item that is this game, or nil when none surely is.
    /// Never the first hit by itself: for "Red Dead Redemption 2" the second
    /// is "Deadrock Redemption 2". The same name wins; then the same name
    /// once an edition (Definitive Edition, Demo) is set aside, the plain
    /// game before an edition and any edition before a demo.
    public static func match(for name: String, in items: [Item]) -> String? {
        let apps = items.filter { $0.type == nil || $0.type == "app" }
        let wanted = normalized(name)
        guard !wanted.isEmpty else { return nil }
        if let exact = apps.first(where: { normalized($0.name) == wanted }) {
            return String(exact.id)
        }
        let base = withoutEdition(wanted)
        let sameGame = apps.filter { withoutEdition(normalized($0.name)) == base }
        let best = sameGame.first { normalized($0.name) == base }
            ?? sameGame.first { !normalized($0.name).hasSuffix(" demo") }
            ?? sameGame.first
        if let best { return String(best.id) }
        // The name given is often the title without its subtitle: "DEATH
        // STRANDING 2" for "DEATH STRANDING 2: ON THE BEACH". Only when one
        // game has that title, so a series' several subtitles pick none.
        let titled = apps.filter { withoutSubtitle($0.name).map(normalized) == wanted }
        let games = titled.filter { !isAddOn(normalized($0.name)) }
        return games.count == 1 ? String(games[0].id) : nil
    }

    /// What stands before a store name's ": " or " - "; nil without one.
    static func withoutSubtitle(_ name: String) -> String? {
        let cuts = [": ", " - ", " – "].compactMap { name.range(of: $0)?.lowerBound }
        return cuts.min().map { String(name[..<$0]) }
    }

    /// Sold beside a game under its name, and never the game.
    private static func isAddOn(_ normalized: String) -> Bool {
        ["upgrade", "soundtrack", "dlc", "season pass", "artbook", "demo"]
            .contains { (" " + normalized + " ").contains(" " + $0 + " ") }
    }

    /// Lower case, accents, ™ and punctuation gone (an apostrophe joins its
    /// word: "Baldur's" is "baldurs"), & as "and", and Roman
    /// numerals of two letters or more as digits ("Diablo II" is "diablo 2").
    /// Single letters stay: "Mega Man X" is not "Mega Man 10".
    public static func normalized(_ name: String) -> String {
        let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "")
        let words = folded.unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
            .split(separator: " ")
            .map { numerals[String($0)] ?? String($0) }
        return words.joined(separator: " ")
    }

    private static let numerals = ["ii": "2", "iii": "3", "iv": "4", "vi": "6",
                                   "vii": "7", "viii": "8", "ix": "9"]

    /// Words a store adds to a game's name for one release of it.
    private static let editions = [
        "demo", "definitive edition", "complete edition", "enhanced edition",
        "special edition", "deluxe edition", "anniversary edition", "ultimate edition",
        "game of the year edition", "goty edition", "goty", "remastered", "legacy", "enhanced",
    ]

    static func withoutEdition(_ normalized: String) -> String {
        var name = normalized
        var trimmed = true
        while trimmed {
            trimmed = false
            for edition in editions where name.hasSuffix(" " + edition) {
                name.removeLast(edition.count + 1)
                trimmed = true
            }
        }
        return name
    }

    /// A file name for what is kept about a game's name: readable, and the
    /// same on every launch (Swift's own hash changes between launches).
    public static func key(forName name: String) -> String? {
        let normalized = normalized(name)
        guard !normalized.isEmpty else { return nil }
        let readable = String(normalized.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == " ") }
            .replacingOccurrences(of: " ", with: "-").prefix(40))
        var hash: UInt32 = 2_166_136_261
        for byte in normalized.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return readable + "-" + String(hash, radix: 16)
    }

    /// How long a miss is believed: a game not on Steam is not searched for
    /// on every launch, but one added to the store later is still found.
    public static let missRetry: TimeInterval = 7 * 24 * 60 * 60

    public static func shouldRetry(missRecordedAt date: Date, now: Date = Date()) -> Bool {
        now.timeIntervalSince(date) > missRetry
    }
}
