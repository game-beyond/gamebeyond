import AppKit
import GameBeyondCore
import SwiftUI

/// Optional components for an existing environment. Application installers
/// belong to Create Environment and cannot be run into an existing one.
struct InstallerView: View {
    @ObservedObject var model: GameBeyondModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Windows extras for \(model.selectedName)")
                        .font(.title.bold())
                    Text("Add these only when a game asks for one or refuses to start.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(24)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !model.wrapperExists {
                        Label("Install \(model.selectedName) first.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    }

                    component(
                        "Visual C++ 2005",
                        "Needed by many games from the mid-2000s.",
                        symbol: "shippingbox",
                        command: "vcrun2005"
                    )
                    component(
                        "Visual C++ 2015–2022",
                        "Needed by many newer Windows games.",
                        symbol: "shippingbox",
                        command: "vcrun2022"
                    )
                    component(
                        "Older DirectX parts",
                        "Sound and graphics helpers older games look for.",
                        symbol: "cube.transparent",
                        command: "directx-legacy"
                    )
                    component(
                        ".NET programs",
                        "Needed by games and launchers written for .NET, such as Batman: Arkham Asylum's.",
                        symbol: "gearshape.2",
                        command: "dotnet"
                    )
                    component(
                        "Microsoft fonts",
                        "Fonts some installers and older games expect.",
                        symbol: "textformat",
                        command: "corefonts"
                    )
                    if model.running {
                        Text("Stop the game before adding extras.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(24)
            }
        }
        .frame(width: 620, height: 460)
    }

    private func component(_ title: String, _ description: String,
                           symbol: String, command: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: 38, height: 38)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(description).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if model.installedComponents.contains(command) {
                Label("Installed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Button("Install") {
                    dismiss()
                    model.run(["component", command], label: "Adding " + title)
                }
                .disabled(model.busy || model.running || !model.wrapperExists)
            }
        }
        .padding(12)
        .background(.quinary, in: RoundedRectangle(cornerRadius: 12))
    }
}
