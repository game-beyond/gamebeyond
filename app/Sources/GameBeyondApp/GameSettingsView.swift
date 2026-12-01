import GameBeyondCore
import SwiftUI

/// A game's Settings and Advanced tabs: how it is shown, what starts it and
/// where it is kept; then Wine's own switches and tools.
struct GameSettingsView: View {
    @ObservedObject var model: GameBeyondModel

    /// Launchers whose embedded browser needs our fix; an update can undo it,
    /// and repair stops and reapplies.
    private var repairable: Bool { ["steam", "rockstar"].contains(model.selected) }

    let tab: GameBeyondModel.GameTab

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if model.running {
                Label("Stop the game to change settings.", systemImage: "lock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if tab == .advanced { advanced } else { settings }
        }
        .disabled(!model.wrapperExists || !model.supported)
        .opacity(model.wrapperExists && model.supported ? 1 : 0.5)
    }

    @ViewBuilder private var settings: some View {
        if let row = model.engineUpdateRow {
            EngineUpdateGroup(model: model, row: row)
        }
        GroupBox {
            VStack(spacing: 0) {
                SettingRow("Desktop", symbol: "rectangle.inset.filled",
                           help: Self.desktopHelp, model: model) {
                    SettingMenu(model.desktop == "off" ? "Own windows"
                                : model.desktop.isEmpty ? "Default" : model.desktop) {
                        ForEach(GameBeyondModel.desktopSizes, id: \.self) { size in
                            Button(size == "off" ? "Own windows" : size) {
                                model.setDesktop(size)
                            }
                        }
                    }
                }
                .disabled(model.busy || model.running)
                if let graphics = model.graphics, !graphics.environmentChoices.isEmpty {
                    GraphicsRow(model: model, options: graphics)
                        .disabled(model.busy || model.running)
                }
                if model.dlssAvailable {
                    SettingRow("DLSS upscaling", symbol: "wand.and.stars",
                               help: Self.dlssHelp, model: model) {
                        SettingSwitch(isOn: model.dlss, set: model.setDLSS)
                    }
                    .disabled(model.busy || model.running)
                }
            }
            .padding(Layout.groupPadding)
        } label: {
            groupLabel("Display", symbol: "display")
        }

        if model.selectedIsCustom {
            GroupBox {
                VStack(spacing: 0) {
                    DetailRow(title: "Starts with", symbol: "scope",
                              detail: model.selectedLaunchTarget ?? "Nothing chosen yet") {
                        Button("Arguments…") { model.editLaunchArguments() }
                            .disabled(model.busy)
                        Button("Choose…") { model.chooseLaunchExecutable() }
                            .disabled(model.busy || model.running)
                    }
                    EnvironmentDiscRow(model: model)
                        .disabled(model.busy || !model.wrapperExists)
                }
                .padding(Layout.groupPadding)
            } label: {
                groupLabel("Starting", symbol: "play")
            }
        }

        GroupBox {
            VStack(spacing: 0) {
                DetailRow(title: "Kept on " + model.selectedLocationName,
                          symbol: "externaldrive", detail: model.selectedStorageDetail) {
                    if let client = model.selectedClient {
                        if model.isMoved(client) {
                            Button("Move Back") { model.moveBack(client) }
                                .disabled(model.busy || model.running)
                        }
                        Button("Move…") { model.move(client) }
                            .disabled(model.busy || model.running)
                    }
                    Button("Show Files") { model.openPrefix() }
                }
                DetailRow(title: "Windows extras", symbol: "shippingbox",
                          detail: "Visual C++, older DirectX and fonts some games need.") {
                    Button("Add…") { model.showComponents() }
                        .disabled(model.busy || model.running)
                }
            }
            .padding(Layout.groupPadding)
        } label: {
            groupLabel("Storage", symbol: "internaldrive")
        }
    }

    @ViewBuilder private var advanced: some View {
        GroupBox {
            VStack(spacing: 0) {
                SettingRow("Windows", symbol: "pc", help: Self.windowsHelp,
                           model: model) {
                    SettingMenu(model.windowsLabel) {
                        ForEach(GameBeyondModel.windowsVersions, id: \.0) { version in
                            Button(version.1) { model.setWindows(version.0) }
                        }
                    }
                }
                .disabled(model.busy || model.running)
                SettingRow("Sharper on Retina", symbol: "sparkles",
                           help: Self.retinaHelp, model: model) {
                    SettingSwitch(isOn: model.retina, set: model.setRetina)
                }
                .disabled(model.busy || model.running)
                SettingRow("Multithreading", symbol: "cpu",
                           help: Self.msyncHelp, model: model) {
                    SettingSwitch(isOn: model.msync, set: model.setMSync)
                }
                .disabled(model.busy || model.running)
                SettingRow("Share Mac folders", symbol: "folder.badge.person.crop",
                           help: Self.homeAccessHelp, model: model) {
                    SettingSwitch(isOn: model.homeAccess, set: model.setHomeAccess)
                }
                .disabled(model.busy || model.running)
            }
            .padding(Layout.groupPadding)
        } label: {
            groupLabel("Compatibility", symbol: "wrench.and.screwdriver")
        }

        GroupBox {
            VStack(spacing: 0) {
                ActionRow(title: "Windows Settings", symbol: "gearshape", model: model) {
                    model.run(["tool", "winecfg"], label: "Opening Windows settings")
                }
                .disabled(model.busy)
                ActionRow(title: "Controllers", symbol: "gamecontroller", model: model) {
                    model.run(["tool", "controllers"], label: "Opening controllers")
                }
                .disabled(model.busy)
                ActionRow(title: "Task Manager", symbol: "list.bullet.rectangle", model: model) {
                    model.run(["tool", "taskmgr"], label: "Opening Task Manager")
                }
                .disabled(model.busy)
                ActionRow(title: "Restart Windows", symbol: "arrow.triangle.2.circlepath", model: model) {
                    model.run(["tool", "reboot"], label: "Restarting Windows")
                }
                .disabled(model.busy)
                if repairable {
                    ActionRow(title: "Repair \(model.selectedName)",
                              symbol: "wrench.and.screwdriver", model: model) {
                        model.run(["repair-ui"], label: "Repairing " + model.selectedName)
                    }
                    .disabled(model.busy)
                }
                if model.hasLogs {
                    ActionRow(title: "Show Logs", symbol: "doc.text.magnifyingglass",
                              model: model) {
                        model.showingLogs = true
                    }
                }
            }
            .padding(Layout.groupPadding)
        } label: {
            groupLabel("Windows tools", symbol: "hammer")
        }
    }

    private func groupLabel(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    static let windowsHelp = "Which Windows the game thinks it is running on. "
        + "Try an older one if an installer refuses to run or a game misbehaves."
    static let desktopHelp = "The size of the Windows desktop the game opens in, "
        + "not the game's own resolution — set that in the game's video options. "
        + "Applies the next time you press Play. \"Own windows\" lets the game "
        + "open ordinary Mac windows, but some dialogs can then land off-screen."
    static let retinaHelp = "Draws the game at your display's full sharpness "
        + "instead of enlarging a half-resolution picture. Windows then counts "
        + "real pixels, so the desktop looks half as big — pick a larger size "
        + "in Settings — and games have up to four times the pixels to draw."
    static let dlssHelp = "In games that offer NVIDIA DLSS, the game draws fewer "
        + "pixels and Apple's MetalFX sharpens the picture back up, for more frames "
        + "per second. Where a game has frame generation, it also adds frames for "
        + "smoother motion. Turn it off if a game misbehaves."
    static let msyncHelp = "Usually makes games with many threads run smoother. "
        + "Turn it off only if a game is unstable."
    static let homeAccessHelp = "Lets the game open your Desktop, Documents, "
        + "Downloads, Music, Pictures and Movies, for one that imports saves or "
        + "mods from them. macOS may then ask for access. Off keeps the game in "
        + "its own folders."
}
