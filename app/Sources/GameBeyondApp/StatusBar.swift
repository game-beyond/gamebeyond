import GameBeyondCore
import SwiftUI

/// The window's foot, under the sidebar and the page alike: every disk games
/// are kept on and how full it is, so room is never something to go and find;
/// what the selected game runs through; and a warning when the Mac lacks
/// something games need.
struct StatusBar: View {
    @ObservedObject var model: GameBeyondModel

    private var engineMissing: Bool { model.system?.needsEngine == true }
    /// Only on a game's or launcher's own page, once its status is read.
    private var showsChain: Bool {
        !model.showingHome && !model.showingCustom && model.detailsLoaded && model.wrapperExists
    }

    var body: some View {
        HStack(spacing: 20) {
            ForEach(model.disks) { DiskItem(disk: $0) }
            Spacer(minLength: 8)
            if showsChain { ChainItem(chain: model.selectedChain) }
            if let waiting = model.updateWaiting {
                Label(waiting, systemImage: "arrow.down.circle")
                    .lineLimit(1)
            }
            if !model.rosettaReady {
                Warning(text: "Rosetta is missing")
            }
            if engineMissing {
                Warning(text: "Windows engine not downloaded")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 30)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .onAppear { model.loadSystemReport() }
    }
}

/// One disk: its name, a bar of how full it is, and the room left.
private struct DiskItem: View {
    let disk: DiskSpace

    private static let barWidth: CGFloat = 48

    private var symbol: String {
        if disk.name == DiskSpace.thisMac { return "laptopcomputer" }
        return disk.connected ? "externaldrive.fill" : "externaldrive.badge.xmark"
    }

    private var help: String {
        guard disk.connected else { return "\(disk.name) is not connected." }
        guard let free = disk.freeBytes, let total = disk.totalBytes else { return disk.name }
        let size = { (bytes: Int64) in bytes.formatted(.byteCount(style: .file)) }
        return "\(size(total - free)) used of \(size(total))"
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
            Text(disk.name)
                .foregroundStyle(.primary)
            if !disk.connected {
                Text("not connected")
            } else {
                if let fraction = disk.usedFraction {
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        Capsule()
                            .fill(fraction > 0.9 ? Color.orange : Color.accentColor)
                            .frame(width: Self.barWidth * fraction)
                    }
                    .frame(width: Self.barWidth, height: 5)
                }
                if let free = disk.freeBytes {
                    Text(free.formatted(.byteCount(style: .file)) + " free")
                        .monospacedDigit()
                }
            }
        }
        .lineLimit(1)
        .fixedSize()
        .help(help)
    }
}

/// The graphics layer, DLSS when on, and quietly the engine version: one
/// line that gives way first when the bar is short of room.
private struct ChainItem: View {
    let chain: GraphicsChain

    private var help: String {
        var parts: [String] = []
        if let layer = chain.layer {
            parts.append("Graphics drawn with " + GraphicsChoice.name(layer)
                         + (chain.upscaling ? ", with DLSS upscaling" : ""))
        }
        if let version = chain.engineVersion { parts.append("Windows engine " + version) }
        return parts.joined(separator: ". ")
    }

    var body: some View {
        let lead = [chain.layer.map(GraphicsChoice.shortName), chain.upscaling ? "DLSS on" : nil]
            .compactMap { $0 }.joined(separator: " · ")
        let engine = chain.engineVersion.map { (lead.isEmpty ? "" : " · ") + "Engine " + $0 } ?? ""
        if !lead.isEmpty || !engine.isEmpty {
            Text("\(lead)\(Text(engine).foregroundStyle(.tertiary))")
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(-1)
                .help(help)
        }
    }
}

private struct Warning: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .lineLimit(1)
    }
}
