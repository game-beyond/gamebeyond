import GameBeyondCore
import SwiftUI

/// A setting as one line: label on the left, a compact control on the right,
/// matching the action rows so every group in the column shares one rhythm.
/// The explanation opens beneath the row rather than as a tooltip.
struct SettingRow<Control: View>: View {
    let title: String
    let symbol: String?
    let help: String?
    @ObservedObject var model: GameBeyondModel
    @ViewBuilder let control: Control

    init(_ title: String, symbol: String? = nil, help: String? = nil,
         model: GameBeyondModel, @ViewBuilder control: () -> Control) {
        self.title = title
        self.symbol = symbol
        self.help = help
        self.model = model
        self.control = control()
    }

    private var showingHelp: Bool { model.visibleHelp == title }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if let symbol {
                    Image(systemName: symbol)
                        .foregroundStyle(.secondary)
                        .frame(width: Layout.sidebarIcon, height: Layout.sidebarIcon)
                }
                Text(title)
                    .lineLimit(1)
                if let help {
                    InfoButton(help: help, showing: showingHelp,
                               action: { model.toggleHelp(title) })
                }
                Spacer(minLength: 8)
                control
                    .fixedSize()
            }
            .frame(minHeight: Layout.rowHeight)
            if let help, showingHelp {
                Text(help)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 4)
            }
        }
        .padding(.horizontal, Layout.rowPadding)
    }
}

/// A switch in a setting row.
struct SettingSwitch: View {
    let isOn: Bool
    let set: (Bool) -> Void

    var body: some View {
        Toggle("", isOn: Binding(get: { isOn }, set: set))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
    }
}

/// A pop-up menu in a setting row, sized to its value.
struct SettingMenu<Items: View>: View {
    let value: String
    @ViewBuilder let items: Items

    init(_ value: String, @ViewBuilder items: () -> Items) {
        self.value = value
        self.items = items()
    }

    var body: some View {
        Menu(value) { items }
            .menuStyle(.button)
            .controlSize(.small)
    }
}

/// A fact with something to do about it: a title, one line beneath, and its
/// buttons on the right.
struct DetailRow<Controls: View>: View {
    let title: String
    let symbol: String
    let detail: String?
    @ViewBuilder let controls: Controls

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: Layout.sidebarIcon, height: Layout.sidebarIcon)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).lineLimit(1)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) { controls }
                .controlSize(.small)
                .fixedSize()
        }
        .frame(minHeight: Layout.rowHeight)
        .padding(.horizontal, Layout.rowPadding)
    }
}
