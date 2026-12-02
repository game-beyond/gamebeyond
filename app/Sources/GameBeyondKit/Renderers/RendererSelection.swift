import GameBeyondSystem

/// What an install records and reports.
public struct InstallPlan: Equatable, Sendable {
    public let additions: [NewEntry]
    public let notes: [String]
    /// the api asked for first, then every api moved with it
    public let apis: [String]
    public let installedBits: [Int]
}

extension RendererDescriptor {
    /// the receipt entry for a renderer serving an api in this prefix, with the
    /// lines reporting it; nil when no bitness the prefix hosts is supported
    func entry(_ renderer: RendererDefinition, api: String, layout: PrefixLayout) throws
        -> (addition: NewEntry, bits: [Int], notes: [String])? {
        var files: [ReceiptFile] = []
        var payloads: [String: PayloadFile] = [:]
        var bits: [Int] = []
        var notes: [String] = []
        for hosted in layout.hostedBits {
            guard let cell = cell(renderer.id, api: api, bits: hosted), cell.supported else { continue }
            bits.append(hosted)
            guard renderer.payloadPath != nil else { continue }
            let directory = layout.systemDirectory(bits: hosted)
            for dll in cell.dlls {
                let payload = try payloadFile(renderer, bits: hosted, dll: dll)
                let path = "\(directory)/\(dll).dll"
                guard payloads[path] == nil else {
                    throw RuntimeError("this prefix has no syswow64 for 32-bit modules: \(layout.root)", code: 2)
                }
                payloads[path] = payload
                files.append(ReceiptFile(bits: hosted, path: path, dll: "\(dll).dll", sha256: payload.sha256, displaced: false))
            }
            notes.append("\(api) \(hosted)-bit → \(renderer.id): \(cell.dlls.count) DLLs into \(directory)")
        }
        guard !bits.isEmpty else { return nil }
        let kind = renderer.payloadPath == nil ? "builtin" : "payload"
        if kind == "builtin" { notes = ["\(api) → \(renderer.id) (builtin; nothing installed, nothing overridden)"] }
        let entry = ReceiptEntry(renderer: renderer.id, api: api, bits: bits, kind: kind, files: files)
        return (NewEntry(entry: entry, payloads: payloads), bits, notes)
    }

    /// APIs that share DLLs (Direct3D 10 and 11) cannot be on different
    /// renderers, so they move as one: installing for an api also moves every
    /// api the receipt records with files this change touches, and any api
    /// whose files under this renderer overlap. If the renderer cannot serve a
    /// recorded one, nothing changes.
    public func planInstall(api: String, renderer: RendererDefinition, receipt: RendererReceipt,
                            layout: PrefixLayout) throws -> InstallPlan {
        guard let first = try entry(renderer, api: api, layout: layout) else {
            let reasons = layout.hostedBits.map { "\n  \($0)-bit: \(cell(renderer.id, api: api, bits: $0)?.reason ?? "")" }
            throw RuntimeError("\(renderer.id) cannot serve \(api) in this prefix:" + reasons.joined(), code: 1)
        }
        let touched = Set(first.addition.entry.files.map(\.path)).union(receipt.recordedPaths(api: api, dllNameSet))
        let recorded = receipt.apisSharing(with: api, paths: touched, dllNameSet)
        var additions = [first.addition]
        var notes = first.notes
        var apis = [api]
        for other in rendererAPIs where other != api {
            if let planned = try entry(renderer, api: other, layout: layout) {
                guard recorded.contains(other) || planned.addition.entry.files.contains(where: { touched.contains($0.path) })
                else { continue }
                additions.append(planned.addition)
                notes.append("\(other) → \(renderer.id) as well: it shares DLLs with \(api)")
                apis.append(other)
            } else if recorded.contains(other) {
                let selected = receipt.entries.first { $0.api == other }?.renderer ?? ""
                throw RuntimeError(
                    "\(api) shares DLLs with \(other), which is selected as \(selected) here, and \(renderer.id) cannot serve \(other); nothing was changed",
                    code: 1)
            }
        }
        return InstallPlan(additions: additions, notes: notes, apis: apis, installedBits: first.bits)
    }

    /// the apis a removal drops: the one asked for and those whose recorded
    /// files overlap it, or every recorded one
    public func removalAPIs(api: String?, receipt: RendererReceipt) -> [String] {
        let recorded = receipt.entries.map(\.api)
        guard let api else { return Array(Set(recorded)).sorted() }
        let wanted = Set([api] + receipt.apisSharing(with: api, paths: receipt.recordedPaths(api: api, dllNameSet), dllNameSet))
        return Array(Set(recorded.filter(wanted.contains))).sorted()
    }
}
