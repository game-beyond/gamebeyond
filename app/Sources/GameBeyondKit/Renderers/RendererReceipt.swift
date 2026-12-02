import Foundation
import GameBeyondSystem

public struct ReceiptFile: Codable, Equatable, Sendable {
    public var bits: Int?
    public var path: String
    public var dll: String?
    public var sha256: String?
    public var displaced: Bool?

    public init(bits: Int?, path: String, dll: String?, sha256: String?, displaced: Bool?) {
        self.bits = bits
        self.path = path
        self.dll = dll
        self.sha256 = sha256
        self.displaced = displaced
    }

    /// only a DLL the engine's descriptor names, directly in the prefix's
    /// system32 or syswow64, is ever acted on
    public func isInside(_ dllNames: Set<String>) -> Bool {
        for directory in ["drive_c/windows/system32/", "drive_c/windows/syswow64/"] where path.hasPrefix(directory) {
            let name = path.dropFirst(directory.count)
            return name.hasSuffix(".dll") && dllNames.contains(String(name.dropLast(4)))
        }
        return false
    }
}

public struct ReceiptEntry: Codable, Equatable, Sendable {
    public var renderer: String
    public var api: String
    public var bits: [Int]?
    public var kind: String?
    public var files: [ReceiptFile]

    public init(renderer: String, api: String, bits: [Int]?, kind: String?, files: [ReceiptFile]) {
        self.renderer = renderer
        self.api = api
        self.bits = bits
        self.kind = kind
        self.files = files
    }

    public func validFiles(_ dllNames: Set<String>) -> [ReceiptFile] { files.filter { $0.isInside(dllNames) } }
}

/// The prefix's .gamebeyond-renderer.json, schema 2: what each api has
/// installed, with paths relative to the prefix, so a copied prefix acts on
/// its own files. Read as untrusted: anything but one document of this exact
/// shape is refused, and a path outside the system directories is ignored.
public struct RendererReceipt: Codable, Equatable, Sendable {
    public static let fileName = ".gamebeyond-renderer.json"
    public static let schemaVersion = 2

    public var schema: Int
    public var entries: [ReceiptEntry]

    public init(entries: [ReceiptEntry] = []) {
        schema = Self.schemaVersion
        self.entries = entries
    }

    public static func decode(_ data: Data) -> RendererReceipt? {
        guard let receipt = try? JSONDecoder().decode(RendererReceipt.self, from: data),
              receipt.schema == schemaVersion,
              receipt.entries.allSatisfy({ rendererAPIs.contains($0.api) }) else { return nil }
        return receipt
    }

    /// the stable words callers look for: the receipt is unreadable and reset gets out
    public static let unreadableMarker = "is not a receipt this tool reads"

    /// the prefix's receipt; a missing one reads as empty
    public static func read(_ layout: PrefixLayout, engine: String) throws -> RendererReceipt {
        switch layout.rootFolder.status(fileName).kind {
        case .missing: return RendererReceipt()
        case .directory: throw RuntimeError(folderMessage(layout), code: 2)
        default: break
        }
        guard let data = layout.rootFolder.read(fileName), let receipt = decode(data) else {
            throw RuntimeError(
                "\(layout.path(fileName)) \(unreadableMarker); run: gamebeyond renderer-tool reset --prefix \(layout.root) --engine \(engine), then choose the graphics setting again",
                code: 2)
        }
        return receipt
    }

    /// a folder where the receipt belongs is not this tool's to delete
    static func folderMessage(_ layout: PrefixLayout) -> String {
        "\(layout.path(fileName)) is a folder, not a renderer receipt; move it out of the prefix, then choose the graphics setting again"
    }

    public func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return ((try? encoder.encode(self)) ?? Data()) + Data("\n".utf8)
    }

    public func ignoredPaths(_ dllNames: Set<String>) -> Int {
        entries.flatMap(\.files).filter { !$0.isInside(dllNames) }.count
    }

    /// valid paths recorded for an api
    public func recordedPaths(api: String, _ dllNames: Set<String>) -> Set<String> {
        Set(entries.filter { $0.api == api }.flatMap { $0.validFiles(dllNames) }.map(\.path))
    }

    /// other apis recorded with a valid file among paths
    public func apisSharing(with api: String, paths: Set<String>, _ dllNames: Set<String>) -> [String] {
        entries.filter { $0.api != api && $0.validFiles(dllNames).contains { paths.contains($0.path) } }.map(\.api)
    }
}
