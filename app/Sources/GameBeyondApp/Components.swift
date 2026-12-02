import AppKit
import GameBeyondCore
import SwiftUI

extension GameClient {
    var color: Color { Color(red: tint.red, green: tint.green, blue: tint.blue) }
}

/// A client's mark. Steam's real icon is read from the installed client;
/// everything else gets its symbol in the vendor's colour.
struct ClientIconView: View {
    let client: GameClient
    let size: CGFloat
    let wrapper: String
    @ObservedObject private var images = ImageCache.shared

    var body: some View {
        if client.id == "steam" {
            SteamIconView(size: size, wrapper: wrapper)
        } else if let path = client.icon, let image = images.image(at: path) {
            // The game's own icon, read from its executable by the runtime.
            // Executables carry 32-pixel icons, so it is drawn on a tile at
            // larger sizes rather than blown up.
            Image(nsImage: image)
                .interpolation(.high)
                .resizable()
                .scaledToFit()
                .frame(width: min(size, 64), height: min(size, 64))
                .frame(width: size, height: size)
                .background(client.color.opacity(size > 48 ? 0.18 : 0),
                            in: RoundedRectangle(cornerRadius: size / 5))
        } else {
            Image(systemName: client.symbol)
                .resizable()
                .scaledToFit()
                .foregroundStyle(client.color)
                .frame(width: size, height: size)
        }
    }
}

struct SteamIconView: View {
    let size: CGFloat

    let wrapper: String
    @ObservedObject private var images = ImageCache.shared

    /// Read from whatever Steam is actually installed rather than kept in this
    /// repository, so the icon matches the user's client and no vendor artwork
    /// is committed here. Using it to identify Steam is ordinary nominative
    /// use; see docs/licensing.md.
    private var steamIcon: NSImage? {
        let candidates = [
            "/Applications/Steam.app/Contents/Resources/Steam.icns",
            NSHomeDirectory() + "/Applications/Steam.app/Contents/Resources/Steam.icns",
            wrapper + "/Contents/drive_c/Program Files (x86)/Steam/public/steam_tray.ico",
        ]
        return candidates.lazy.compactMap(images.image(at:)).first
    }

    var body: some View {
        Group {
            if let image = steamIcon {
                Image(nsImage: image).resizable()
            } else {
                Image(systemName: "gamecontroller.fill").resizable()
            }
        }
        .scaledToFit()
        .frame(width: size, height: size)
    }
}

/// One row shape for the sidebar, so icons share a column and every label
/// starts at the same x whatever the icon is.
struct SidebarRow<Icon: View>: View {
    let title: String
    var selected: Bool = false
    @ViewBuilder let icon: Icon

    init(title: String, selected: Bool = false, @ViewBuilder icon: () -> Icon) {
        self.title = title
        self.selected = selected
        self.icon = icon()
    }

    var body: some View {
        HStack(spacing: 10) {
            icon
                .frame(width: Layout.sidebarIcon, height: Layout.sidebarIcon)
            Text(title)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            selected ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .contentShape(Rectangle())
    }
}

/// Tooltips need a hover and a wait, and read as decoration. Clicking this
/// reveals the explanation in place instead.
struct InfoButton: View {
    let help: String
    let showing: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: showing ? "info.circle.fill" : "info.circle")
                .font(.caption)
                .foregroundStyle(showing ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Section titles share one quiet style, sentence case, so the window reads
/// as prose rather than a control panel.
struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

enum Layout {
    /// Icons share this column width so sidebar labels align.
    static let sidebarIcon: CGFloat = 22
    /// One height for every settings row, so the groups keep an even rhythm.
    static let rowHeight: CGFloat = 36
    static let groupPadding: CGFloat = 6
    /// Rows inset their content this much from the group's edge.
    static let rowPadding: CGFloat = 6
    /// A row for a launcher or a way to add a game: a larger icon.
    static let itemIcon: CGFloat = 32
    static let itemSpacing: CGFloat = 12
}

/// A tappable row in the inspector. Icons sit in a fixed column, like the
/// sidebar's, so every label starts at the same x whatever symbol is used.
struct ActionRow: View {
    let title: String
    let symbol: String
    var role: ButtonRole? = nil
    /// Rows are flat by default, so without hover nothing says they are
    /// controls until you click one.
    @ObservedObject var model: GameBeyondModel
    let action: () -> Void

    private var hovering: Bool { model.hoveredRow == title }

    var body: some View {
        Button(role: role, action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .frame(width: Layout.sidebarIcon, height: Layout.sidebarIcon)
                Text(title)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .frame(height: Layout.rowHeight)
            .padding(.horizontal, Layout.rowPadding)
            .background(
                hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                in: RoundedRectangle(cornerRadius: 6)
            )
        }
        .buttonStyle(.borderless)
        .onHover { model.hoveredRow = $0 ? title : nil }
    }
}

/// One stateful CD/DVD control: choose or replace an image, mount/eject it,
/// and clear the remembered association without multiplying inspector actions.
struct EnvironmentDiscRow: View {
    @ObservedObject var model: GameBeyondModel

    private var mounted: Binding<Bool> {
        Binding(
            get: { model.selectedDiscIsMounted },
            set: { model.setEnvironmentDiscMounted($0) }
        )
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "opticaldisc")
                .frame(width: Layout.sidebarIcon, height: Layout.sidebarIcon)
            VStack(alignment: .leading, spacing: 0) {
                Text("CD/DVD Image")
                Text(model.selectedDiscName ?? "None selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(model.selectedDiscImage ?? "Select a disc image")
            }
            Spacer(minLength: 6)
            Button {
                model.chooseEnvironmentDisc()
            } label: {
                Image(systemName: model.selectedDiscImage == nil
                      ? "folder.badge.plus" : "folder")
            }
            .buttonStyle(.borderless)
            .help(model.selectedDiscImage == nil ? "Select an image" : "Replace the image")
            .accessibilityLabel(model.selectedDiscImage == nil ? "Select an image"
                                                               : "Replace the image")

            if model.selectedDiscImage != nil {
                Toggle("Mounted", isOn: mounted)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .help(model.selectedDiscIsMounted ? "Eject the image" : "Mount the image")
                Button {
                    model.clearEnvironmentDisc()
                } label: {
                    Image(systemName: "xmark.circle")
                }
                .buttonStyle(.borderless)
                .help("Eject and forget the image")
                .accessibilityLabel("Eject and forget the image")
            }
        }
        .frame(minHeight: 40)
        .padding(.horizontal, Layout.rowPadding)
    }
}

/// A game client in the sidebar: its own environment when installed, an offer
/// to create one when not. Selecting a row points the window at it.
struct ClientRow: View {
    let client: GameClient
    @ObservedObject var model: GameBeyondModel

    private var isInstalling: Bool { model.installing.contains(client.id) }
    private var isRunning: Bool { model.isRunning(client.id) }
    private var hasEnvironment: Bool { client.hasEnvironment || isInstalling }
    private var size: Int64? {
        model.environmentSizes[client.id].flatMap { $0 > 0 ? $0 : nil }
    }

    /// The disk a moved environment lives on, then its size.
    private var idleDetail: String? {
        let parts = [model.diskName(of: client).map { "On " + $0 },
                     size.map { $0.formatted(.byteCount(style: .file)) }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// One line under every name, so the eye learns where to look.
    private var status: (text: String, color: Color)? {
        if isInstalling { return ("Installing…", .accentColor) }
        if isRunning { return ("Running", .green) }
        if client.state == .incomplete { return ("Needs attention", .orange) }
        if client.state == .offline {
            return ((model.diskName(of: client) ?? "Disk") + " not connected", .secondary)
        }
        return nil
    }

    var body: some View {
        HStack(spacing: 10) {
            ClientIconView(client: client, size: Layout.sidebarIcon,
                           wrapper: model.wrapper(for: client))
                .opacity(hasEnvironment ? 1 : 0.65)
                .frame(width: Layout.sidebarIcon, height: Layout.sidebarIcon)
            VStack(alignment: .leading, spacing: 1) {
                Text(client.name)
                    .lineLimit(1)
                    .foregroundStyle(hasEnvironment ? .primary : .secondary)
                if let status {
                    HStack(spacing: 5) {
                        if isInstalling {
                            ProgressView().controlSize(.mini)
                        } else {
                            Circle().fill(status.color).frame(width: 6, height: 6)
                        }
                        Text(status.text)
                            .font(.caption)
                            .foregroundStyle(status.color)
                            .lineLimit(1)
                        // Its size is of no use while it cannot be reached,
                        // and left no room to say which disk.
                        if let size, client.state != .offline {
                            Text(size.formatted(.byteCount(style: .file)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let detail = idleDetail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("Up to this much is freed by removing it. Windows files "
                            + "shared with your other games count here too.")
                }
            }
            Spacer(minLength: 4)
            if isRunning {
                Button { model.stop(client) } label: {
                    Image(systemName: "stop.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .disabled(model.isBusy(client.id))
                .help("Stop \(client.name)")
                .accessibilityLabel("Stop \(client.name)")
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .contextMenu { ClientMenu(client: client, model: model) }
    }
}

extension View {
    /// The one loading state: the real layout with its text greyed to blocks
    /// and nothing clickable, so a screen keeps its shape while it is read.
    func skeleton(_ loading: Bool) -> some View {
        redacted(reason: loading ? .placeholder : [])
            .allowsHitTesting(!loading)
            .animation(.easeOut(duration: 0.15), value: loading)
    }
}

/// What can be done to an environment, the same wherever it is offered: on
/// right-click in the sidebar and under the "more" button on its page.
struct ClientMenu: View {
    let client: GameClient
    @ObservedObject var model: GameBeyondModel

    private var isRunning: Bool { model.isRunning(client.id) }
    private var locked: Bool { isRunning || model.isBusy(client.id) }

    var body: some View {
        if client.state == .offline {
            Button("Remove…", systemImage: "trash", role: .destructive) { model.remove(client) }
                .disabled(model.isBusy(client.id))
        } else if client.hasEnvironment {
            Button("Rename…", systemImage: "pencil") { model.rename(client) }
                .disabled(model.isBusy(client.id))
            Button("Show Files", systemImage: "folder") { model.openPrefix(of: client) }
            Button("Move…", systemImage: "externaldrive") { model.move(client) }
                .disabled(locked)
            // Every option is always listed, greyed when it does not apply,
            // so the menu keeps one shape.
            Button("Move Back to This Mac", systemImage: "laptopcomputer") {
                model.moveBack(client)
            }
            .disabled(locked || !model.isMoved(client))
            Divider()
            // A launcher hidden in its tray has no window macOS can raise;
            // this asks it to open one again.
            Button("Show Window", systemImage: "macwindow") {
                model.bringSteamForward(environment: client.id)
            }
            .disabled(!isRunning)
            Button("Stop", systemImage: "stop.fill") { model.stop(client) }
                .disabled(!isRunning)
            Button("Remove…", systemImage: "trash", role: .destructive) { model.remove(client) }
                .disabled(locked)
        }
    }
}

/// A warning that needs reading, not a status line to skim past, with what
/// can be done about it on the right.
struct Notice<Actions: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let actions: Actions

    init(title: String, detail: String, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.detail = detail
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 12) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.callout.weight(.semibold))
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            Spacer(minLength: 0)
            actions
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }
}

extension Notice where Actions == EmptyView {
    init(title: String, detail: String) {
        self.init(title: title, detail: detail) {}
    }
}

/// A disk holding games is unplugged: the same card on Home and on a game's
/// own page, with whatever can still be done.
struct DiskNotConnectedCard<Actions: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let actions: Actions

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "externaldrive.badge.xmark")
        } description: {
            Text(detail)
        } actions: {
            actions
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
}
