import GameBeyondCore
import SwiftUI

/// The window's foot, under the sidebar and the page alike: every disk games
/// are kept on and how full it is, so room is never something to go and find;
/// and a warning when the Mac lacks something games need.
struct StatusBar: View {
    @ObservedObject var model: GameBeyondModel

    private var engineMissing: Bool { model.system?.needsEngine == true }

    var body: some View {
        HStack(spacing: 20) {
            ForEach(model.disks) { DiskItem(disk: $0) }
            Spacer(minLength: 8)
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

private struct Warning: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .lineLimit(1)
    }
}
