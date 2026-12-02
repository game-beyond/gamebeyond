import Foundation
import GameBeyondSystem

/// A payload DLL in the engine, with the hash its SHA256SUMS lists for it.
public struct PayloadFile: Equatable, Sendable {
    public let source: String
    public let sha256: String

    public init(source: String, sha256: String) {
        self.source = source
        self.sha256 = sha256
    }
}

extension RendererDescriptor {
    public static func architecture(bits: Int) -> String {
        bits == 32 ? "i386-windows" : "x86_64-windows"
    }

    /// "<arch>/<file>" -> sha256, from a payload's SHA256SUMS; nil if it has none
    public func checksums(payload: String) -> [String: String]? {
        guard let data = RegularFile.read(engineRoot + "/" + payload + "/SHA256SUMS", limit: 1 << 20),
              let text = String(data: data, encoding: .utf8) else { return nil }
        var sums: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let hash = String(parts[0])
            var name = parts[1].drop { $0 == " " }
            if name.hasPrefix("*") { name = name.dropFirst() }
            if SHA256File.isValid(hash) { sums[String(name)] = hash }
        }
        return sums
    }

    /// every hash any payload of this engine lists: a file with one of these is ours
    public func knownHashes() -> Set<String> {
        Set(renderers.compactMap(\.payloadPath).flatMap { checksums(payload: $0)?.values.map { $0 } ?? [] })
    }

    /// the payload DLL a renderer installs for one bitness, checked against SHA256SUMS
    public func payloadFile(_ renderer: RendererDefinition, bits: Int, dll: String) throws -> PayloadFile {
        guard let payload = renderer.payloadPath else {
            throw RuntimeError("\(renderer.id) has no payload", code: 2)
        }
        let architecture = Self.architecture(bits: bits)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: engineRoot + "/" + payload + "/" + architecture,
                                             isDirectory: &isDirectory), isDirectory.boolValue else {
            throw RuntimeError("descriptor names a payload this artifact does not carry: \(payload)/\(architecture)", code: 2)
        }
        let relative = "\(architecture)/\(dll).dll"
        let source = "\(engineRoot)/\(payload)/\(relative)"
        guard FileStatus(source).kind == .regular else {
            throw RuntimeError("payload is incomplete: \(payload)/\(relative)", code: 2)
        }
        guard let sha256 = checksums(payload: payload)?[relative] else {
            throw RuntimeError("\(payload)/SHA256SUMS lists no hash for \(relative); this engine copy is damaged", code: 2)
        }
        return PayloadFile(source: source, sha256: sha256)
    }
}
