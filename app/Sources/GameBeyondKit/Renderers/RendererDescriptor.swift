import Foundation
import GameBeyondSystem

public let rendererAPIs = ["d3d9", "d3d10", "d3d11", "d3d12"]

/// One renderer's verdict for one api at one bitness.
public struct RendererCell: Decodable, Sendable {
    public let api: String
    public let bits: Int
    public let status: String
    public let dlls: [String]
    public let dllOverrides: String
    public let reason: String?
    public let knownIssues: String?

    enum CodingKeys: String, CodingKey {
        case api, bits, status, dlls, dllOverrides, reason, knownIssues
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        api = try container.decode(String.self, forKey: .api)
        bits = try container.decode(Int.self, forKey: .bits)
        status = try container.decode(String.self, forKey: .status)
        dlls = try container.decodeIfPresent([String].self, forKey: .dlls) ?? []
        dllOverrides = try container.decodeIfPresent(String.self, forKey: .dllOverrides) ?? ""
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
        knownIssues = try container.decodeIfPresent(String.self, forKey: .knownIssues)
    }

    public var supported: Bool { status == "supported" }
}

public struct RendererDefinition: Decodable, Sendable {
    public let id: String
    /// shown to people; the id when absent
    public let name: String?
    public let payload: String?
    public let apis: [RendererCell]

    /// a payload renderer copies DLLs; a builtin one is Wine's own
    public var payloadPath: String? { payload.flatMap { $0.isEmpty ? nil : $0 } }
}

/// The engine's share/gamebeyond/renderers/renderers.json, schema 1: what
/// each renderer serves, and where its payload DLLs and their SHA256SUMS are.
public struct RendererDescriptor: Sendable {
    public static let relativePath = "share/gamebeyond/renderers/renderers.json"

    public let engineRoot: String
    public let raw: Data
    public let engine: String
    public let defaultRenderer: [String: String]
    public let renderers: [RendererDefinition]

    private struct Document: Decodable {
        let schema: Int
        let engine: String
        let defaultRenderer: [String: String]
        let renderers: [RendererDefinition]
    }

    public static func load(engineRoot: String) throws -> RendererDescriptor {
        let path = engineRoot + "/" + relativePath
        guard FileStatus(path).exists else {
            throw RuntimeError("no renderer descriptor at \(relativePath) — this engine predates renderer selection", code: 2)
        }
        guard let raw = RegularFile.read(path) else {
            throw RuntimeError("cannot read \(path)", code: 2)
        }
        return try RendererDescriptor(engineRoot: engineRoot, raw: raw, path: path)
    }

    init(engineRoot: String, raw: Data, path: String) throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let schema = try? decoder.decode(SchemaOnly.self, from: raw) else {
            throw RuntimeError("\(path) is not one JSON object of the form GameBeyond reads", code: 2)
        }
        guard schema.schema == 1 else {
            throw RuntimeError(
                "\(path) has renderer schema \(schema.schema); this GameBeyond reads schema 1, so this environment's engine is \(schema.schema > 1 ? "newer" : "older") than it understands",
                code: 2)
        }
        guard let document = try? decoder.decode(Document.self, from: raw) else {
            throw RuntimeError("\(path) is not one JSON object of the form GameBeyond reads", code: 2)
        }
        for renderer in document.renderers {
            if let payload = renderer.payloadPath, !Self.isContained(payload) {
                throw RuntimeError("refusing: the descriptor's payload \(payload) leads outside the engine", code: 2)
            }
            for name in renderer.apis.flatMap(\.dlls) where !Self.isDLLName(name) {
                throw RuntimeError("refusing: the descriptor names a DLL \(name) that is not a plain name", code: 2)
            }
        }
        self.engineRoot = engineRoot
        self.raw = raw
        engine = document.engine
        defaultRenderer = document.defaultRenderer
        renderers = document.renderers
    }

    private struct SchemaOnly: Decodable { let schema: Int }

    /// relative, no empty or ".." component: lexically inside the engine
    static func isContained(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/") else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != ".." && $0 != "." }
    }

    public static func isDLLName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 95
        }
    }

    public func renderer(_ id: String) -> RendererDefinition? {
        renderers.first { $0.id == id }
    }

    public func cell(_ renderer: String, api: String, bits: Int) -> RendererCell? {
        self.renderer(renderer)?.apis.first { $0.api == api && $0.bits == bits }
    }

    /// the WINEDLLOVERRIDES fragment for a selection: both bitnesses' fragments,
    /// once if they are the same, since a launcher cannot know a title's bitness
    public func fragment(api: String, renderer requested: String?) throws -> String {
        guard rendererAPIs.contains(api) else { throw RuntimeError("unknown api: \(api)", code: 2) }
        let renderer = requested.flatMap { $0.isEmpty ? nil : $0 } ?? defaultRenderer[api] ?? ""
        guard self.renderer(renderer) != nil else { throw RuntimeError("unknown renderer: \(renderer)", code: 2) }
        var out = ""
        for bits in [32, 64] {
            let fragment = cell(renderer, api: api, bits: bits)?.dllOverrides ?? ""
            if !fragment.isEmpty && out != fragment { out = out.isEmpty ? fragment : out + ";" + fragment }
        }
        return out
    }

    /// the only names this tool ever touches in a prefix
    public var dllNameSet: Set<String> { Set(dllNames()) }

    /// every DLL name a renderer installs for an api, or for all apis
    public func dllNames(api: String? = nil) -> [String] {
        let names = renderers.flatMap(\.apis).filter { api == nil || $0.api == api }.flatMap(\.dlls)
        return Array(Set(names)).sorted()
    }
}
