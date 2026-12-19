import GameBeyondCore
import SwiftUI

/// A round button for the sidebar: quiet until the pointer is on it.
struct SidebarRoundButtonStyle: ButtonStyle {
    var tint: Color = .secondary
    /// On a selected row: white on the selection's colour.
    var prominent = false
    /// What `hoveredControl` holds while the pointer is on this button.
    let key: String
    @ObservedObject var model: GameBeyondModel

    private var hovering: Bool { model.hoveredControl == key }

    private var fill: Color { prominent ? .white : tint }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(hovering ? (prominent ? tint : .white) : fill)
            .frame(width: 22, height: 22)
            .background(fill.opacity(hovering ? 1 : 0.18), in: .circle)
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .contentShape(.circle)
            .onHover { model.hoveredControl = $0 ? key : (hovering ? nil : model.hoveredControl) }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

/// A game client in the sidebar. Every state is the same shape: icon tile
/// with a badge, name, one line of status, and one control at the end.
struct ClientRow: View {
    let client: GameClient
    @ObservedObject var model: GameBeyondModel
    private var hoverKey: String { "sidebar:" + client.id }
    private var hovering: Bool { model.hoveredRow == hoverKey }
    /// Set on the selected row, where colours would fight the selection.
    @Environment(\.backgroundProminence) private var prominence

    private var selected: Bool { prominence == .increased }

    private var status: SidebarStatus {
        SidebarStatus.resolve(
            name: client.name, state: client.state,
            installing: model.installing.contains(client.id),
            running: model.isRunning(client.id),
            busyLabel: model.isBusy(client.id) ? model.busyLabels[client.id] ?? "Working" : nil,
            progress: model.progresses[client.id],
            disk: model.diskName(of: client))
    }

    private var isOffline: Bool { client.state == .offline }
    private var size: String? {
        model.environmentSizes[client.id].flatMap { $0 > 0 ? $0 : nil }
            .map { $0.formatted(.byteCount(style: .file)) }
    }

    private var color: Color {
        switch status {
        case .working: .accentColor
        case .running: .green
        case .needsAttention: .orange
        case .offline, .idle: .secondary
        }
    }

    private var badge: String? {
        switch status {
        case .running: "play.fill"
        case .needsAttention: "exclamationmark"
        case .offline: "bolt.slash.fill"
        case .working, .idle: nil
        }
    }

    /// Where it is kept, then its size; a state takes the place's turn.
    private var detail: String {
        let place = status.text ?? ("On " + (model.diskName(of: client) ?? "this Mac"))
        // Its size is of no use while it cannot be reached.
        return [place, isOffline ? nil : size].compactMap { $0 }.joined(separator: " · ")
    }

    private var icon: some View {
        ClientIconView(client: client, size: Layout.sidebarIcon,
                       wrapper: model.wrapper(for: client))
            .saturation(isOffline ? 0 : 1)
            .opacity(isOffline ? 0.55 : 1)
            .frame(width: Layout.sidebarTile, height: Layout.sidebarTile)
            .background(client.color.opacity(isOffline ? 0.06 : 0.16),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                if let badge {
                    Image(systemName: badge)
                        .font(.system(size: 6, weight: .black))
                        .foregroundStyle(.white)
                        .frame(width: 13, height: 13)
                        .background(isOffline ? Color.gray : color, in: .circle)
                        .overlay(Circle().strokeBorder(.white.opacity(selected ? 1 : 0),
                                                       lineWidth: 1))
                        .offset(x: 4, y: 4)
                }
            }
    }

    var body: some View {
        HStack(spacing: 10) {
            icon
            VStack(alignment: .leading, spacing: 1) {
                Text(client.name)
                    .fontWeight(.medium)
                    .foregroundStyle(isOffline && !selected ? .secondary : .primary)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.8))
                                              : AnyShapeStyle(color))
                    .help(status == .idle
                        ? "Up to this much is freed by removing it. Windows files "
                            + "shared with your other games count here too."
                        : detail)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            // one slot of one size, so nothing shifts as states change
            trailing.frame(width: 22, height: 22)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { model.hoveredRow = $0 ? hoverKey : (hovering ? nil : model.hoveredRow) }
        .contextMenu { ClientMenu(client: client, model: model) }
        .animation(.easeOut(duration: 0.15), value: status)
    }

    /// One thing at the row's end: progress, Stop, or the menu on hover.
    @ViewBuilder private var trailing: some View {
        switch status {
        case .working(_, let progress):
            if let progress {
                ProgressView(value: progress).progressViewStyle(.circular).controlSize(.small)
            } else {
                ProgressView().controlSize(.small)
            }
        case .running:
            Button { model.stop(client) } label: { Image(systemName: "stop.fill") }
                .buttonStyle(SidebarRoundButtonStyle(tint: .red, prominent: selected,
                                                     key: hoverKey, model: model))
                .help("Stop \(client.name)")
                .accessibilityLabel("Stop \(client.name)")
        case .needsAttention, .offline, .idle:
            Menu {
                ClientMenu(client: client, model: model)
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button)
            .buttonStyle(SidebarRoundButtonStyle(prominent: selected, key: hoverKey, model: model))
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(hovering ? 1 : 0)
            .help("Options for \(client.name)")
            .accessibilityLabel("Options for \(client.name)")
        }
    }
}
