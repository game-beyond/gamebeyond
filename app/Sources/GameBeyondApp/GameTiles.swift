import AppKit
import GameBeyondCore
import SwiftUI

/// Installed games, most recently played first, so the common case is one
/// click rather than a trip through Steam's own library.
struct GameShelf: View {
    @ObservedObject var model: GameBeyondModel

    /// How many to offer at a glance. The shelf is for resuming what you were
    /// playing; a full library belongs in Steam.
    static let recentLimit = 5

    private var visible: [SteamGame] {
        // Whatever is running belongs at the top, whether or not Steam has
        // recorded a LastPlayed for it yet.
        let ordered = model.games.sorted { a, b in
            let aRunning = model.isRunning(a)
            let bRunning = model.isRunning(b)
            if aRunning != bRunning { return aRunning }
            return SteamLibrary.recentlyPlayedFirst(a, b)
        }
        return model.showingAllGames ? ordered : Array(ordered.prefix(Self.recentLimit))
    }

    private var hidden: Int { max(0, model.games.count - Self.recentLimit) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(model.games.isEmpty ? "No games yet"
                         : model.games.count > Self.recentLimit && !model.showingAllGames
                         ? "Recently played" : "Your games")
            GameGrid(games: visible, model: model, more: MoreGames(
                title: "More games",
                detail: "Install in " + model.selectedName) {
                    if model.running {
                        model.bringSteamForward(environment: model.selected)
                    } else {
                        model.launchSelected()
                    }
                })
            if hidden > 0 {
                Button(model.showingAllGames
                       ? "Show fewer"
                       : "Show all \(model.games.count) games") {
                    model.showingAllGames.toggle()
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
    }

    /// - Parameter graphics: a choice other than Automatic, so it is never hidden.
    static func subtitle(for game: SteamGame, graphics: String? = nil) -> String {
        var parts: [String] = []
        if let played = game.lastPlayed {
            let style = RelativeDateTimeFormatter()
            style.unitsStyle = .full
            parts.append("Played " + style.localizedString(for: played, relativeTo: Date()))
        } else {
            parts.append("Not played yet")
        }
        if game.sizeOnDisk > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: game.sizeOnDisk,
                                                   countStyle: .file))
        }
        if let graphics { parts.append(graphics) }
        return parts.joined(separator: " · ")
    }
}

/// Games as tiles, one shape wherever games are listed (Home, a launcher's
/// Games tab): a library reads by its covers.
struct GameGrid: View {
    let games: [SteamGame]
    @ObservedObject var model: GameBeyondModel
    /// The way to more games, as the last tile; with only a few games, faint
    /// empty slots after it fill out the first row.
    var more: MoreGames?

    private static let minimum: CGFloat = 120
    private static let spacing: CGFloat = 14

    /// As many as the adaptive grid fits across.
    private static func columns(width: CGFloat) -> Int {
        max(1, Int((width + spacing) / (minimum + spacing)))
    }

    private var emptySlots: Int {
        max(0, model.gameGridColumns - games.count - (more == nil ? 0 : 1))
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.minimum, maximum: 170),
                                     spacing: Self.spacing)],
                  alignment: .leading, spacing: 16) {
            ForEach(games) { game in GameTile(game: game, model: model) }
            if let more { MoreGamesTile(more: more, model: model) }
            ForEach(0..<emptySlots, id: \.self) { _ in EmptySlot() }
        }
        // the count, not the width: called only when it changes
        .onGeometryChange(for: Int.self) { Self.columns(width: $0.size.width) } action: { columns in
            if model.gameGridColumns != columns { model.gameGridColumns = columns }
        }
    }
}

/// Where more games come from: adding your own, or a launcher's store.
struct MoreGames {
    let title: String
    let detail: String
    let action: () -> Void
}

/// A tile the shape of a cover, outlined: the way to the next game.
private struct MoreGamesTile: View {
    let more: MoreGames
    @ObservedObject var model: GameBeyondModel

    private var hoverKey: String { "more-games:" + more.title }
    private var hovering: Bool { model.hoveredRow == hoverKey }

    var body: some View {
        Button(action: more.action) {
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: GameArt.cornerRadius)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .foregroundStyle(hovering ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .background(RoundedRectangle(cornerRadius: GameArt.cornerRadius)
                        .fill(.quaternary.opacity(hovering ? 0.8 : 0.4)))
                    .aspectRatio(2 / 3, contentMode: .fit)
                    .overlay {
                        Image(systemName: "plus")
                            .font(.system(size: 26, weight: .medium))
                            .foregroundStyle(hovering ? AnyShapeStyle(.tint)
                                                      : AnyShapeStyle(.secondary))
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(more.title)
                        .fontWeight(.medium)
                        .lineLimit(2, reservesSpace: true)
                    Text(more.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { model.hoveredRow = $0 ? hoverKey : nil }
        .onDisappear { if hovering { model.hoveredRow = nil } }
    }
}

/// A faint cover-shaped space, so a short library still reads as a shelf.
private struct EmptySlot: View {
    var body: some View {
        RoundedRectangle(cornerRadius: GameArt.cornerRadius)
            .fill(.quaternary.opacity(0.35))
            .aspectRatio(2 / 3, contentMode: .fit)
            .frame(maxHeight: .infinity, alignment: .top)
            .accessibilityHidden(true)
    }
}

/// One game: its cover filling the tile, its name and one line beneath,
/// and Play over the cover on hover.
struct GameTile: View {
    let game: SteamGame
    @ObservedObject var model: GameBeyondModel

    private var isRunning: Bool { model.isRunning(game) }
    private var hovering: Bool { model.hoveredRow == "game:" + game.id }

    var body: some View {
        Button {
            if isRunning {
                model.bringSteamForward(environment: game.environment)
            } else {
                model.play(game)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                GameArt(game: game, iconSize: 56, model: model)
                    .overlay {
                        ZStack {
                            RoundedRectangle(cornerRadius: GameArt.cornerRadius)
                                .fill(.black.opacity(0.3))
                            Image(systemName: isRunning ? "macwindow" : "play.fill")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 48, height: 48)
                                .glassEffect(.regular, in: .circle)
                        }
                        .opacity(hovering ? 1 : 0)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if hovering, let layer = model.graphicsLayer(for: game) {
                            LayerBadge(layer: layer)
                        }
                    }
                    .shadow(color: .black.opacity(hovering ? 0.3 : 0.15), radius: hovering ? 8 : 4,
                            y: 2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(game.name)
                        .fontWeight(.medium)
                        .lineLimit(2, reservesSpace: true)
                    Text(isRunning ? "Running" : GameShelf.subtitle(
                        for: game, graphics: model.graphicsLabel(for: game)))
                        .font(.caption)
                        .foregroundStyle(isRunning ? AnyShapeStyle(.tint)
                                                   : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(game.name)
        .disabled(model.isBusy(game.environment))
        // over the card, not in it: a button inside a button gets no clicks
        .overlay(alignment: .topTrailing) {
            GameMenuButton(game: game, model: model).padding(6)
        }
        .onHover { model.hoveredRow = $0 ? "game:" + game.id : nil }
        .gameMenu(game, model: model)
    }
}

/// The graphics layer drawing a game, small in its poster's corner.
private struct LayerBadge: View {
    let layer: String

    var body: some View {
        Text(GraphicsChoice.shortName(layer))
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .glassEffect(.regular, in: .capsule)
            .padding(6)
            .accessibilityLabel("Graphics: " + GraphicsChoice.name(layer))
    }
}

/// A game's art in one shape, 2:3, wherever it is: its cover, or else its
/// icon on a panel in its launcher's colour, so a grid stays even and art
/// arriving later takes the space already kept for it. As wide as it is
/// given.
struct GameArt: View {
    let game: SteamGame
    let iconSize: CGFloat
    @ObservedObject var model: GameBeyondModel
    @ObservedObject private var images = ImageCache.shared

    static let cornerRadius: CGFloat = 10

    private var client: GameClient? {
        model.clients.first { $0.id == game.environment }
    }

    var body: some View {
        let coverPath = model.coverPath(for: game)
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                if let coverPath, let cover = images.image(at: coverPath) {
                    Image(nsImage: cover)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        Rectangle().fill(.quaternary)
                        Rectangle().fill(LinearGradient(
                            colors: [(client?.color ?? .accentColor).opacity(0.45),
                                     (client?.color ?? .accentColor).opacity(0.12)],
                            startPoint: .top, endPoint: .bottom))
                        // While a cover is loading the panel stays plain, so
                        // an icon does not flash up only to be replaced.
                        if coverPath.map(images.hasLoaded) ?? true { icon }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
    }

    /// A launcher title's own icon, else its environment's.
    @ViewBuilder private var icon: some View {
        if let path = model.titleIcons[game.id], let image = images.image(at: path) {
            Image(nsImage: image)
                .interpolation(.high)
                .resizable()
                .scaledToFit()
                .frame(width: iconSize, height: iconSize)
        } else if let client {
            ClientIconView(client: client, size: iconSize, wrapper: model.wrapper(for: client))
        } else {
            Image(systemName: "gamecontroller.fill")
                .font(.system(size: iconSize / 2))
                .foregroundStyle(.secondary)
        }
    }
}

extension View {
    /// The slim glass card, or, for a game with a wide banner, that banner
    /// behind it, darkened and drawn as dark so white text and the buttons
    /// read the same in light and dark appearance.
    func gameCard(banner: String?) -> some View {
        modifier(GameCardBackground(banner: banner))
    }
}

private struct GameCardBackground: ViewModifier {
    let banner: String?
    @ObservedObject private var images = ImageCache.shared

    func body(content: Content) -> some View {
        if let banner, let image = images.image(at: banner) {
            content
                .environment(\.colorScheme, .dark)
                .background {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .overlay(LinearGradient(
                            colors: [.black.opacity(0.8), .black.opacity(0.45)],
                            startPoint: .leading, endPoint: .trailing))
                        .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: 18))
        } else {
            content.glassEffect(.regular, in: .rect(cornerRadius: 18))
        }
    }
}
