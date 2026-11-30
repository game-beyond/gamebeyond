import AppKit
import GameBeyondCore

/// Icons and covers, loaded off the main actor and kept in memory. A view
/// drawing one asked the disk on every render, and a moved game's icon sits
/// on an external disk that may be asleep or gone.
@MainActor
final class ImageCache: ObservableObject {
    static let shared = ImageCache()

    private struct Entry {
        let image: NSImage?
        let modified: Date?
        let checked: Date
    }

    @Published private var entries: [String: Entry] = [:]
    private var loading: Set<String> = []
    /// How long a loaded image is trusted before its date is looked at again.
    private static let recheck: TimeInterval = 5 * 60

    /// The image at a path as last loaded; nil until it is, or when there
    /// is none. Asking starts the load, or a check that it has not changed.
    func image(at path: String) -> NSImage? {
        let entry = entries[path]
        if entry.map({ Date().timeIntervalSince($0.checked) > Self.recheck }) ?? true {
            load(path, known: entry?.modified)
        }
        return entry?.image
    }

    /// False while the first load of a path is still out, so a view can keep
    /// a placeholder rather than show something else that is then replaced.
    func hasLoaded(_ path: String) -> Bool { entries[path] != nil }

    private func load(_ path: String, known: Date?) {
        // One at a time per path, so a disk that stopped answering holds one
        // load, not one per render.
        guard loading.insert(path).inserted else { return }
        Task {
            let (modified, data) = await BlockingWork.value { () -> (Date?, Data?) in
                let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[
                    .modificationDate] as? Date
                guard modified == nil || modified != known else { return (modified, nil) }
                return (modified, FileManager.default.contents(atPath: path))
            }
            loading.remove(path)
            let unchanged = modified != nil && modified == known
            let image = unchanged ? entries[path]?.image : data.flatMap(NSImage.init(data:))
            entries[path] = Entry(image: image, modified: modified, checked: Date())
        }
    }
}
