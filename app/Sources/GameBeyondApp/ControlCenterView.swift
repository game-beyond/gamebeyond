import AppKit
import GameBeyondCore
import SwiftUI

/// Where the window is pointed: Home, Add a Game, Settings, or one game.
enum Destination: Hashable {
    case home, add, settings, game(String)
}

struct ControlCenterView: View {
    @ObservedObject var model: GameBeyondModel

    private var destination: Binding<Destination?> {
        Binding(
            get: {
                if model.showingHome { return .home }
                if model.showingCustom { return .add }
                if model.showingSettings { return .settings }
                return .game(model.selected)
            },
            set: { value in
                switch value {
                case .home, .none: model.showHome()
                case .add: model.showCustom()
                case .settings: model.showSettings()
                case .game(let id): model.select(id)
                }
            }
        )
    }


    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            Group {
                if model.showingHome {
                    HomeView(model: model)
                        .navigationTitle("Home")
                } else if model.showingCustom {
                    ScrollView { CustomInstallView(model: model) }
                        .navigationTitle("Add a Game")
                } else if model.showingSettings {
                    ScrollView { SettingsView(model: model) }
                        .navigationTitle("Settings")
                } else {
                    ScrollView { content }
                        .navigationTitle(model.selectedName)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) { addProblems }
            // the sidebar already says where you are; the window keeps its
            // name for the Window menu and Mission Control
            .toolbar(removing: .title)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
        .navigationSplitViewColumnWidth(min: 220, ideal: 250)
        .safeAreaInset(edge: .bottom, spacing: 0) { StatusBar(model: model) }
        .frame(minWidth: 820, minHeight: 460)
        .sheet(isPresented: $model.showingLogs) {
            LogsView(model: model)
        }
        .sheet(isPresented: $model.showingInstaller) {
            InstallerView(model: model)
                .onAppear { model.loadClients() }
        }
        .onAppear {
            NSApp.activate(ignoringOtherApps: true)
            model.refresh()
            model.loadClients()
            model.startPolling()
        }
        .onDisappear { model.stopPolling() }
    }

    /// An add that did not happen is said wherever the user is: it may have
    /// taken minutes, and they will have gone elsewhere meanwhile.
    @ViewBuilder private var addProblems: some View {
        if !model.addProblems.isEmpty {
            VStack(spacing: 8) {
                ForEach(model.addProblems) { problem in
                    // The sheet holds one file at a time, so with another
                    // waiting there Try Again says what is in the way.
                    let waiting = model.pendingInstaller.map {
                        " To try again, first add or cancel \($0.lastPathComponent) in Add a Game."
                    }
                    Notice(title: problem.reason == nil
                               ? "Adding \(problem.request.name) was cancelled"
                               : "Could not add \(problem.request.name)",
                           detail: (problem.reason ?? "It stopped before anything was installed.")
                               + (waiting ?? "")) {
                        Button("Try Again") { model.tryAgain(problem) }
                            .disabled(waiting != nil)
                        Button("Dismiss") { model.dismiss(problem) }
                    }
                }
            }
            .padding(.horizontal, 30)
            .padding(.top, 12)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background)
        }
    }

    private var sidebar: some View {
        List(selection: destination) {
            Label("Home", systemImage: "house.fill").tag(Destination.home)
            Label("Add a Game", systemImage: "plus.app.fill").tag(Destination.add)
            Label("Settings", systemImage: "gearshape.fill").tag(Destination.settings)

            Section("Your library") {
                if model.environmentClients.isEmpty {
                    Text("Games you add show up here.")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                } else {
                    ForEach(model.environmentClients) { client in
                        ClientRow(client: client, model: model)
                            .tag(Destination.game(client.id))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("GameBeyond")
    }

    // MARK: centre

    /// A slim header with the one thing to do, then tabs: the games, the
    /// settings, and Wine's own tools, each a screen of its own.
    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !model.runtimeAvailable {
                Notice(title: "GameBeyond is not installed correctly.",
                       detail: "Expected \(GameBeyondPaths.manager). Reinstall the app.")
            }

            // Its disk is unplugged: nothing here can be read or changed, so
            // say that once, the way Home does, with the one thing left to do.
            if let client = model.selectedClient, client.state == .offline {
                let disk = model.diskName(of: client) ?? "Its disk"
                DiskNotConnectedCard(title: "\(disk) is not connected",
                                     detail: "Connect it to play \(client.name).") {
                    Button("Forget \(client.name)…", role: .destructive) { model.remove(client) }
                }
            } else {
                connectedContent
            }
        }
        // the empty toolbar strip above is already the top margin
        .padding([.horizontal, .bottom], 30)
        .padding(.top, 4)
        .frame(maxWidth: 760, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var connectedContent: some View {
            gameCard

            if let options = model.graphics {
                D3DMetalNeeded(model: model, options: options)
            }

            if let notice = model.graphicsNotice, notice.environment == model.selected {
                GraphicsNoticeView(notice: notice, model: model)
            }

            if tabs.count > 1 {
                Picker("", selection: $model.gameTab) {
                    ForEach(tabs, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }

            // Until this game has been read, what is here belongs to the one
            // before it: keep the layout, grey the contents.
            Group {
                if tab == .games {
                    GameShelf(model: model)
                } else {
                    GameSettingsView(model: model, tab: tab)
                }
            }
            .skeleton(model.loadingDetails)
    }

    /// A launcher lists the games inside it; a game of your own has none, so
    /// it has no Games tab.
    private var tabs: [GameBeyondModel.GameTab] {
        let hasGames = model.wrapperExists && model.supported && model.selectedIsInstalled
            && (!model.games.isEmpty || !model.selectedIsCustom)
        return hasGames ? [.games, .settings, .advanced] : [.settings, .advanced]
    }

    private var tab: GameBeyondModel.GameTab {
        tabs.contains(model.gameTab) ? model.gameTab : .settings
    }

    /// The game in one row: its icon, name and facts, and the one thing to
    /// do; beneath, only while something is happening, what. When the
    /// actions leave the text too little room (a long button in a narrow
    /// window) they move under it, so neither the
    /// text nor a button label is cut short.
    private var gameCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 16) {
                    identity
                    Spacer(minLength: 8)
                    actions
                }
                VStack(alignment: .leading, spacing: 12) {
                    identity
                    actions
                }
            }
            if model.busy || model.activityFailed || (model.running && model.runningGame != nil) {
                statusLine
            }
        }
        .padding(18)
        .gameCard(banner: model.selectedBanner)
    }

    /// Icon, name, facts and, when there is something to say, the state.
    private var identity: some View {
        HStack(alignment: .center, spacing: 16) {
            Group {
                if let client = model.selectedClient {
                    ClientIconView(client: client, size: 64,
                                   wrapper: model.wrapper(for: client))
                } else {
                    SteamIconView(size: 64, wrapper: model.wrapper)
                }
            }
            .shadow(color: .black.opacity(0.3), radius: 8, y: 3)

            VStack(alignment: .leading, spacing: 3) {
                Text(model.selectedName)
                    .font(.title2.weight(.bold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                // Wraps rather than cutting a fact off in a narrow window.
                if !model.facts.isEmpty {
                    Text(model.facts)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .skeleton(model.loadingDetails)
                }
                if !model.loadingDetails, let played = model.lastPlayedText {
                    Text(played)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                // "Ready to play" needs no saying beside a Play button.
                if !model.busy, !model.running, let state = model.stateDescription {
                    Text(state)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // The width below which the actions go underneath instead.
            .frame(minWidth: 200, idealWidth: 200, alignment: .leading)
            .layoutPriority(1)
        }
    }

    /// Play, and beside a failed install the way past it: the rest of what can be done to a game is on
    /// its sidebar row's right-click menu.
    private var actions: some View {
        HStack(spacing: 10) {
            // An installer that reports an error has often installed the game.
            if model.canRetry, model.selectedNeedsLaunchExecutable {
                Button("Choose What Starts the Game") { model.chooseLaunchExecutable() }
                    .controlSize(.large)
            }
            primaryAction
        }
        .fixedSize()
    }

    /// One thing to do. Which one depends on how far this game has got.
    @ViewBuilder private var primaryAction: some View {
        if model.isInstallingSelected {
            ProgressView().controlSize(.regular)
        } else if model.wrapperExists, !model.supported {
            if model.running {
                bigButton("Stop", symbol: "stop.fill", role: .destructive) { model.stopSelected() }
            } else {
                bigButton("Remove", symbol: "trash", role: .destructive) {
                    if let client = model.selectedClient { model.remove(client) }
                }
            }
        } else if model.canRetry {
            bigButton("Try Again", symbol: "arrow.clockwise") { model.retry() }
                .disabled(model.installsBlocked)
        } else if !model.wrapperExists {
            bigButton("Install", symbol: "square.and.arrow.down") {
                if let client = model.selectedClient { model.install(client) }
            }
            .disabled(model.selectedClient == nil || model.installsBlocked)
        } else if model.selectedClient?.state == .incomplete {
            bigButton("Finish Installing", symbol: "arrow.clockwise") {
                if let client = model.selectedClient { model.install(client) }
            }
            .disabled(model.installsBlocked)
        } else if !model.selectedIsInstalled {
            bigButton("Install", symbol: "arrow.down.circle") {
                if let client = model.selectedClient { model.install(client) }
            }
            .disabled(model.selectedClient == nil || model.installsBlocked)
        } else if model.selectedNeedsLaunchExecutable {
            bigButton("Choose What Starts the Game", symbol: "scope") {
                model.chooseLaunchExecutable()
            }
        } else if model.running {
            // In Play's place, so the one button is always where the eye goes.
            bigButton("Stop", symbol: "stop.fill", role: .destructive) { model.stopSelected() }
                .keyboardShortcut(".", modifiers: [.command])
                .disabled(model.busy)
        } else {
            bigButton("Play", symbol: "play.fill") { model.launchSelected() }
                .keyboardShortcut(.return, modifiers: [.command])
        }
    }

    private func bigButton(_ title: String, symbol: String, role: ButtonRole? = nil,
                           tint: Color = .accentColor,
                           action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Label(title, systemImage: symbol).frame(minWidth: 70)
        }
        .buttonStyle(.glassProminent)
        .tint(tint)
        .controlSize(.large)
        .disabled(model.busy)
    }

    /// Only while something is happening: progress, a failure, or the game
    /// that is running. Rosetta only appears when it is missing.
    private var statusLine: some View {
        HStack(spacing: 12) {
            // Which game a launcher is running; Stop already says it runs.
            if model.running, let game = model.runningGame {
                Circle().fill(Color.green).frame(width: 8, height: 8)
                Text(game)
                    .font(.caption.weight(.medium))
            }

            if model.busy, let note = model.activityNote {
                Label(note, systemImage: "externaldrive.badge.xmark")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .help(note)
            }

            if model.busy {
                Text(model.visibleActivity)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let progress = model.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .frame(maxWidth: 160)
                    Text(progress.formatted(.percent.precision(.fractionLength(0))))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            } else if model.activityFailed {
                Label(model.visibleActivity, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(model.visibleActivity)
            }

            Spacer(minLength: 8)

            if model.cancellable {
                Button("Cancel", role: .destructive) { model.cancelCurrent() }
                    .buttonStyle(.borderless)
            }
        }
    }
}

private extension GameBeyondModel {
    /// One line of facts under the name: Windows, disk, size.
    var facts: String {
        // Not yet read: a line of the usual length, shown greyed out.
        guard !loadingDetails else { return "Windows 10 · On this Mac · 00,00 GB" }
        // Windows is only known from a status that could be read.
        var parts = wrapperExists ? [profile == "winxp32" ? "Windows XP" : windowsLabel] : []
        if let client = selectedClient {
            if let disk = diskName(of: client) { parts.append("On " + disk) }
            if let size = environmentSizes[client.id], size > 0 {
                parts.append(size.formatted(.byteCount(style: .file)))
            }
        }
        return parts.joined(separator: " · ")
    }

    /// When it was last played, on a line of its own under the facts.
    var lastPlayedText: String? {
        selectedClient?.lastPlayed.map {
            let style = RelativeDateTimeFormatter()
            style.unitsStyle = .full
            return "Played " + style.localizedString(for: $0, relativeTo: Date())
        }
    }

    /// Under the title, only what the button beside it does not already say.
    var stateDescription: String? {
        if !runtimeAvailable || isInstallingSelected { return nil }
        if !wrapperExists {
            return environmentClients.isEmpty
                ? "Setting up takes a few minutes and about 600 MB." : nil
        }
        if !supported {
            return "Made by an older GameBeyond and cannot run any more. "
                + "Remove it and add the game again."
        }
        return nil
    }
}
