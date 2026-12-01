import AppKit
import GameBeyondCore
import SwiftUI

/// Home answers the two questions that span environments: what do I own, and
/// can I play it now. The last game played is the hero, because resuming is
/// the common reason to open this at all.
struct HomeView: View {
    @ObservedObject var model: GameBeyondModel

    private var hero: SteamGame? { model.allGames.first }
    private var rest: [SteamGame] { Array(model.allGames.dropFirst()) }
    /// Where games are installed from, so a launcher with nothing in it yet is
    /// still one click away.
    private var launchers: [GameClient] {
        model.environmentClients.filter { model.isLauncher($0) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                SystemCheckRow(model: model)
                RosettaRow(model: model)
                EngineDownloadRow(model: model)
                if !model.hasLoaded {
                    loading
                } else if let hero {
                    HeroCard(game: hero, model: model)
                } else {
                    empty
                }

                if model.hasLoaded, !rest.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle("Your games")
                        GameGrid(games: rest, model: model)
                    }
                }

                if model.hasLoaded, !launchers.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle("Launchers")
                        GroupBox {
                            VStack(spacing: 0) {
                                ForEach(launchers) { client in
                                    LauncherRow(client: client, model: model)
                                }
                            }
                            .padding(Layout.groupPadding)
                        }
                    }
                }

                if model.hasLoaded {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle("Settings")
                        AppSettings(model: model)
                    }
                }
            }
            .padding(30)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: Set(model.allGames.map(\.environment))) {
            model.loadGraphics(for: Set(model.allGames.map(\.environment)))
        }
    }

    /// The disks holding games that are not connected: those games exist,
    /// so their absence is never shown as an empty library.
    private var unpluggedDisks: [String] {
        UnpluggedDisks.names(model.environmentClients.filter { $0.state == .offline }
            .map { model.diskName(of: $0) })
    }

    /// Shown only until the first read lands, so the window never flashes
    /// "nothing installed" at someone who has games.
    private var loading: some View {
        HeroCard(game: SteamGame(appID: "", name: "Reading your library",
                                 installDirectory: "", sizeOnDisk: 0),
                 model: model)
            .skeleton(true)
    }

    @ViewBuilder private var empty: some View {
        if let unplugged = UnpluggedDisks.notConnected(unpluggedDisks) {
            ContentUnavailableView {
                Label(unplugged, systemImage: "externaldrive.badge.xmark")
            } description: {
                Text(UnpluggedDisks.connectToSee(unpluggedDisks))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 30)
            .glassEffect(.regular, in: .rect(cornerRadius: 16))
        } else {
            emptyLibrary
        }
    }

    private var emptyLibrary: some View {
        ContentUnavailableView {
            Label(model.environmentClients.isEmpty ? "Nothing installed yet" : "No games yet",
                  systemImage: "gamecontroller")
        } description: {
            if !model.environmentClients.isEmpty {
                Text("Install a game in one of your launchers, or add your own.")
            }
        } actions: {
            Button("Add a Game", systemImage: "plus.app.fill") { model.showCustom() }
                .buttonStyle(.glassProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
}

/// What applies to the whole app rather than one game, in the same rows as
/// a game's own settings.
struct AppSettings: View {
    @ObservedObject var model: GameBeyondModel

    var body: some View {
        GroupBox {
            VStack(spacing: 0) {
                // The only thing the app sends out: game names, to Steam's
                // store search. Off, nothing is asked and kept covers stay.
                DetailRow(title: "Download cover art", symbol: "photo.on.rectangle",
                          detail: "Looks up your games by name on Steam's store.") {
                    SettingSwitch(isOn: model.downloadsCoverArt) {
                        model.downloadsCoverArt = $0
                    }
                }
                D3DMetalRow(model: model)
                DetailRow(title: "GameBeyond's files", symbol: "folder", detail: nil) {
                    Button("Show Files") { model.revealDataFolder() }
                }
                RemoveEverythingRow(model: model)
            }
            .padding(Layout.groupPadding)
        }
    }
}

/// The game you were last playing, given the space that implies.
struct HeroCard: View {
    let game: SteamGame
    @ObservedObject var model: GameBeyondModel

    private var isRunning: Bool { model.isRunning(game) }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            GameArt(game: game, iconSize: 36, model: model)
                .frame(width: 64)
                .shadow(color: .black.opacity(0.3), radius: 6, y: 2)

            VStack(alignment: .leading, spacing: 3) {
                SectionTitle(isRunning ? "Now playing" : "Continue")
                Text(game.name)
                    .font(.title2.weight(.bold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(GameShelf.subtitle(for: game, graphics: model.graphicsLabel(for: game)))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            VStack {

                Button(role: isRunning ? .destructive : nil) {
                    if isRunning {
                        if let client = model.clients.first(where: { $0.id == game.environment }) {
                            model.stop(client)
                        }
                    } else {
                        model.play(game)
                    }
                } label: {
                    Label(isRunning ? "Stop" : "Play",
                          systemImage: isRunning ? "stop.fill" : "play.fill")
                        .frame(minWidth: 70)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(model.isBusy(game.environment))
            }
        }
        .padding(18)
        .gameCard(banner: model.bannerPath(for: game))
        .gameMenu(game, model: model)
    }
}

/// A launcher on Home: what it holds, and the way into it.
struct LauncherRow: View {
    let client: GameClient
    @ObservedObject var model: GameBeyondModel

    /// What it holds; where it is kept is in the sidebar and the status bar.
    private var detail: String {
        if client.state == .offline {
            return (model.diskName(of: client) ?? "Disk") + " not connected"
        }
        let games = model.allGames.filter { $0.environment == client.id }.count
        return games == 0 ? "No games yet" : "\(games) game\(games == 1 ? "" : "s")"
    }

    var body: some View {
        HStack(spacing: Layout.itemSpacing) {
            ClientIconView(client: client, size: Layout.itemIcon, wrapper: model.wrapper(for: client))
                .frame(width: Layout.itemIcon, height: Layout.itemIcon)
            VStack(alignment: .leading, spacing: 1) {
                Text(client.name).fontWeight(.medium).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Open") { model.select(client.id) }
        }
        .padding(.horizontal, Layout.rowPadding)
        .padding(.vertical, 7)
    }
}
