import AppKit
import GameBeyondCore
import SwiftUI

/// The selected environment's logs, searchable, rather than a Finder window
/// of files a player would have to open one by one.
struct LogsView: View {
    @ObservedObject var model: GameBeyondModel
    @StateObject private var reader = LogReader()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let files = model.logFiles
        VStack(spacing: 0) {
            HStack {
                Text("Logs for \(model.selectedName)")
                    .font(.title2.bold())
                Spacer()
                Button("Show in Finder") { model.openLogs() }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(20)

            HStack(spacing: 10) {
                Picker("Log", selection: $reader.file) {
                    ForEach(files, id: \.self) { file in
                        Text(file.lastPathComponent).tag(Optional(file))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 240)
                TextField("Search, such as err d3d11", text: $reader.query)
                    .textFieldStyle(.roundedBorder)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)

            Divider()

            ScrollView([.vertical, .horizontal]) {
                Text(reader.shown)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
        .frame(width: 860, height: 580)
        .onAppear { reader.file = files.first }
    }
}

@MainActor
final class LogReader: ObservableObject {
    @Published var file: URL? { didSet { load() } }
    @Published var query = "" { didSet { filter() } }
    @Published private(set) var shown = ""
    private var text = ""

    /// Wine logs grow without bound; the end is what explains a failure.
    private static let limit: UInt64 = 512 * 1024

    private func load() {
        text = file.map(Self.tail) ?? ""
        filter()
    }

    private func filter() {
        let lines = LogSearch.matching(text, query: query)
        shown = lines.isEmpty || text.isEmpty ? "Nothing matches." : lines.joined(separator: "\n")
    }

    private static func tail(_ file: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > limit ? size - limit : 0)
        return String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
    }
}
