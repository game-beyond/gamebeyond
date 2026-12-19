import AppKit
import GameBeyondCore
import SwiftUI

/// Every way to add a game, as one short list: a file of your own first,
/// then the launchers. Where it will be kept sits at the foot, because it
/// applies to all of them.
struct CustomInstallView: View {
    @ObservedObject var model: GameBeyondModel

    private var confirming: Binding<Bool> {
        Binding(get: { model.pendingInstaller != nil },
                set: { if !$0 { model.cancelPendingInstaller() } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SystemCheckRow(model: model)
            RosettaRow(model: model)
            EngineDownloadRow(model: model)
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("From a file you have")
                GroupBox {
                    VStack(spacing: 0) {
                        AddRow(title: "Installer", detail: "An .exe or .msi you downloaded.",
                               symbol: "arrow.down.app", action: "Choose…", prominent: true) {
                            model.chooseWindowsInstaller()
                        }
                        AddRow(title: "Disc image", detail: "An .iso or .img of the game disc.",
                               symbol: "opticaldisc", action: "Choose…") {
                            model.chooseDiscImage()
                        }
                    }
                    .padding(Layout.groupPadding)
                }
                .disabled(model.installsBlocked)
            }

            if !model.installableClients.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle("Launchers")
                    GroupBox {
                        VStack(spacing: 0) {
                            ForEach(model.installableClients) { client in
                                AddRow(title: client.name, detail: nil, symbol: client.symbol,
                                       tint: client.color, action: "Add") {
                                    model.createEnvironment(for: client)
                                }
                                .disabled(model.isBusy(client.id))
                            }
                        }
                        .padding(Layout.groupPadding)
                    }
                    .disabled(model.installsBlocked)
                }
            }

            HStack(spacing: 8) {
                Text("New games are kept on")
                LocationMenu(model: model)
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            Spacer(minLength: 0)
        }
        // the empty toolbar strip above is already the top margin
        .padding([.horizontal, .bottom], 30)
        .padding(.top, 4)
        .frame(maxWidth: 720, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: confirming) { AddGameSheet(model: model) }
    }
}

/// One thing that can be added: what it is on the left, the button on the right.
private struct AddRow: View {
    let title: String
    let detail: String?
    let symbol: String
    var tint: Color = .accentColor
    let action: String
    var prominent = false
    let run: () -> Void

    var body: some View {
        HStack(spacing: Layout.itemSpacing) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: Layout.itemIcon, height: Layout.itemIcon)
                .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if prominent {
                Button(action, action: run).buttonStyle(.borderedProminent)
            } else {
                Button(action, action: run)
            }
        }
        .padding(.horizontal, Layout.rowPadding)
        .padding(.vertical, 7)
    }
}

/// Where new environments go: this Mac, or a folder such as one on an
/// external disk.
struct LocationMenu: View {
    @ObservedObject var model: GameBeyondModel

    var body: some View {
        Menu(model.newEnvironmentFolderName) {
            Button("This Mac") { model.newEnvironmentFolder = nil }
            Button("Choose a Folder…") { model.chooseNewEnvironmentFolder() }
        }
        .menuStyle(.button)
        .fixedSize()
    }
}

/// After a file is chosen: confirm the name it suggested and where the game
/// goes. The Windows XP switch is here, off, for the few games that need it.
private struct AddGameSheet: View {
    @ObservedObject var model: GameBeyondModel

    private var classic: Binding<Bool> {
        Binding(get: { model.newEnvironmentProfile == .winxp32 },
                set: { model.newEnvironmentProfile = $0 ? .winxp32 : .modern })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add a Game").font(.title3.weight(.semibold))

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    Text("Name").foregroundStyle(.secondary)
                    TextField("Name", text: $model.newEnvironmentName)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("File").foregroundStyle(.secondary)
                    Text(model.pendingInstaller?.lastPathComponent ?? "")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(model.pendingInstaller?.path ?? "")
                }
                GridRow {
                    Text("Kept on").foregroundStyle(.secondary)
                    LocationMenu(model: model)
                }
            }

            if let message = model.newEnvironmentNameMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if let failure = model.addFailure {
                Label("Could not add it: " + failure, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Toggle(isOn: classic) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Older game (Windows XP)")
                    Text(EnvironmentProfile.winxp32.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.cancelPendingInstaller() }
                    .keyboardShortcut(.cancelAction)
                Button("Add and Install") { model.addPendingInstaller() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canInstallCustom)
            }
        }
        .padding(22)
        .frame(width: 440)
    }
}
