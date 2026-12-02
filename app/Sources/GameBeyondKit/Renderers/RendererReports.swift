import Foundation
import GameBeyondSystem

/// The read-only commands: none takes the lock or changes anything.
extension RendererTool {
    /// selection per api, and whether each selected renderer's files still hash
    /// to what the receipt recorded; an api with no selection is unverified if
    /// one of its DLLs is a payload nobody recorded
    public func statusJSON(prefix: String) throws {
        let layout = try PrefixLayout.open(prefix)
        let receipt = try RendererReceipt.read(prefix: layout.root, engine: descriptor.engineRoot)
        let known = descriptor.knownHashes()
        var selected = OrderedPairs<String>(), verified = OrderedPairs<Bool>()
        for api in orderedAPIs(descriptor.defaultRenderer.keys) {
            let stray = descriptor.dllNames(api: api).contains { name in
                RendererSweep.systemDirectories.contains { directory in
                    SHA256File.hash(layout.path("\(directory)/\(name).dll")).map(known.contains) ?? false
                }
            }
            selected[api] = descriptor.defaultRenderer[api]
            verified[api] = !(stray && !receipt.entries.contains { $0.api == api })
        }
        for entry in receipt.entries {
            selected[entry.api] = entry.renderer
            verified[entry.api] = entry.files.allSatisfy { file in
                guard file.isInside, let recorded = file.sha256 else { return false }
                return SHA256File.hash(layout.path(file.path)) == recorded
            }
        }
        out("{\n  \"engine\": \(JSONText.quote(descriptor.engine)),\n  \"selected\": \(selected.json { JSONText.quote($0) }),\n  \"verified\": \(verified.json { $0 ? "true" : "false" })\n}")
    }

    public func status(prefix: String) throws {
        let layout = try PrefixLayout.open(prefix)
        let receipt = try RendererReceipt.read(prefix: layout.root, engine: descriptor.engineRoot)
        for api in rendererAPIs {
            if let entry = receipt.entries.first(where: { $0.api == api }) {
                out("  \(pad(api, 6)) \(entry.renderer)")
            } else {
                out("  \(pad(api, 6)) \(descriptor.defaultRenderer[api] ?? "-") (default, nothing installed)")
            }
        }
    }

    /// the WINEDLLOVERRIDES fragment of every receipt entry, joined
    public func overrides(prefix: String) throws {
        let layout = try PrefixLayout.open(prefix)
        let receipt = try RendererReceipt.read(prefix: layout.root, engine: descriptor.engineRoot)
        var fragments: [String] = []
        for entry in receipt.entries {
            guard let fragment = try? descriptor.fragment(api: entry.api, renderer: entry.renderer),
                  !fragment.isEmpty, !fragments.contains(fragment) else { continue }
            fragments.append(fragment)
        }
        out("WINEDLLOVERRIDES=" + fragments.joined(separator: ";"))
    }

    public func list() {
        out("engine: \(descriptor.engine)")
        out("")
        out("\(pad("renderer", 9)) \(pad("api", 6)) \(pad("bits", 5)) \(pad("status", 12)) detail")
        for renderer in descriptor.renderers {
            for cell in renderer.apis {
                let detail = [cell.reason, cell.knownIssues].compactMap { $0 }.first { !$0.isEmpty } ?? ""
                out("\(pad(renderer.id, 9)) \(pad(cell.api, 6)) \(pad(String(cell.bits), 5)) \(pad(cell.status, 12)) "
                    + detail.replacingOccurrences(of: "\n", with: " "))
            }
        }
        out("")
        let defaults = orderedAPIs(descriptor.defaultRenderer.keys).map { "\($0)=\(descriptor.defaultRenderer[$0] ?? "")" }
        out("defaults: " + defaults.joined(separator: ", "))
        out("select with: gamebeyond renderer-tool install --api API --renderer ID --prefix DIR --engine DIR")
    }

    /// the known apis in their order, then any others sorted
    private func orderedAPIs(_ keys: Dictionary<String, String>.Keys) -> [String] {
        rendererAPIs.filter(keys.contains) + keys.filter { !rendererAPIs.contains($0) }.sorted()
    }

    private func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
    }
}

/// A JSON object's members in the order they were first set.
struct OrderedPairs<Value> {
    private var keys: [String] = []
    private var values: [String: Value] = [:]

    subscript(key: String) -> Value? {
        get { values[key] }
        set {
            if values[key] == nil, newValue != nil { keys.append(key) }
            values[key] = newValue
            if newValue == nil { keys.removeAll { $0 == key } }
        }
    }

    func json(_ encode: (Value) -> String) -> String {
        guard !keys.isEmpty else { return "{}" }
        let members = keys.map { "    \(JSONText.quote($0)): \(encode(values[$0]!))" }
        return "{\n" + members.joined(separator: ",\n") + "\n  }"
    }
}

enum JSONText {
    static func quote(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
