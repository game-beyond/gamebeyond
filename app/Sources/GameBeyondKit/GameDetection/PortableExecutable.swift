import Foundation

/// What a Windows program's headers say about it: the DLLs it imports, delay
/// loaded ones included, and whether it is a .NET program (a CLR header).
/// Nil for anything that is not a readable PE file.
public struct PortableExecutable: Equatable, Sendable {
    /// Lower-case DLL names, such as "d3d9.dll".
    public let imports: [String]
    public let isDotNet: Bool

    public init?(path: String) {
        // a regular file only: opening a pipe named like a DLL waits forever
        var status = stat()
        guard stat(path, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
              let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        self.init { offset, count in
            guard (try? handle.seek(toOffset: offset)) != nil,
                  let data = try? handle.read(upToCount: count) else { return nil }
            return [UInt8](data)
        }
    }

    /// `read(offset, count)` returns up to `count` bytes from `offset`.
    init?(read: @escaping (UInt64, Int) -> [UInt8]?) {
        guard let dos = read(0, 0x40), dos.count == 0x40, dos[0] == 0x4D, dos[1] == 0x5A
        else { return nil }
        let peOffset = UInt64(dos.uint32(at: 0x3C))
        guard let coff = read(peOffset, 24), coff.count == 24,
              coff[0..<4].elementsEqual([0x50, 0x45, 0, 0]) else { return nil }
        let sectionCount = Int(coff.uint16(at: 6))
        let optionalSize = Int(coff.uint16(at: 20))
        guard let optional = read(peOffset + 24, optionalSize + 40 * sectionCount),
              optional.count == optionalSize + 40 * sectionCount, optionalSize >= 2 else { return nil }
        let directoryStart: Int
        let imageBase: UInt64
        switch optional.uint16(at: 0) {
        case 0x10B:
            directoryStart = 96
            imageBase = optionalSize >= 32 ? UInt64(optional.uint32(at: 28)) : 0
        case 0x20B:
            directoryStart = 112
            imageBase = optionalSize >= 32 ? optional.uint64(at: 24) : 0
        default: return nil
        }
        guard optionalSize >= directoryStart else { return nil }
        let directoryCount = min(Int(optional.uint32(at: directoryStart - 4)),
                                 (optionalSize - directoryStart) / 8)
        func directory(_ index: Int) -> (rva: UInt32, size: UInt32)? {
            guard index < directoryCount else { return nil }
            let at = directoryStart + index * 8
            let entry = (optional.uint32(at: at), optional.uint32(at: at + 4))
            return entry.0 == 0 || entry.1 == 0 ? nil : entry
        }
        let sections = (0..<sectionCount).map { index in
            Section(bytes: Array(optional[(optionalSize + 40 * index)..<(optionalSize + 40 * index + 40)]))
        }
        let image = Image(sections: sections, read: read)
        var names: [String] = []
        if let imports = directory(1) {
            names += image.names(at: imports.rva, stride: 20, nameField: 12) { _, rva in rva }
        }
        if let delayed = directory(13) {
            // attribute bit 0 clear: an old linker's addresses, not RVAs
            names += image.names(at: delayed.rva, stride: 32, nameField: 4) { attributes, name in
                attributes & 1 == 1 ? name : UInt32(truncatingIfNeeded: UInt64(name) &- imageBase)
            }
        }
        imports = Array(Set(names)).sorted()
        isDotNet = directory(14) != nil
    }
}

private struct Section {
    let virtualAddress: UInt32
    let virtualSize: UInt32
    let rawSize: UInt32
    let rawOffset: UInt32

    init(bytes: [UInt8]) {
        virtualSize = bytes.uint32(at: 8)
        virtualAddress = bytes.uint32(at: 12)
        rawSize = bytes.uint32(at: 16)
        rawOffset = bytes.uint32(at: 20)
    }
}

/// The program's sections, to turn an address in memory into a file offset.
private struct Image {
    let sections: [Section]
    let read: (UInt64, Int) -> [UInt8]?
    /// Beyond any real program's; a damaged table is not read forever.
    static let maximumEntries = 4096

    func offset(_ rva: UInt32) -> UInt64? {
        for section in sections {
            let span = max(section.virtualSize, section.rawSize)
            if rva >= section.virtualAddress, UInt64(rva) < UInt64(section.virtualAddress) + UInt64(span) {
                let inside = rva - section.virtualAddress
                guard inside < section.rawSize else { return nil }
                return UInt64(section.rawOffset) + UInt64(inside)
            }
        }
        return nil
    }

    /// The DLL names of a table of `stride`-byte entries ending in one of
    /// zeros; `nameRVA(first field, name field)` reads an entry's name address.
    func names(at rva: UInt32, stride: Int, nameField: Int,
               nameRVA: (UInt32, UInt32) -> UInt32) -> [String] {
        guard let start = offset(rva) else { return [] }
        var names: [String] = []
        for index in 0..<Self.maximumEntries {
            guard let entry = read(start + UInt64(index * stride), stride), entry.count == stride,
                  entry.contains(where: { $0 != 0 }) else { break }
            if let at = offset(nameRVA(entry.uint32(at: 0), entry.uint32(at: nameField))),
               let bytes = read(at, 256), let end = bytes.firstIndex(of: 0), end > 0,
               let name = String(bytes: bytes[..<end], encoding: .ascii) {
                names.append(name.lowercased())
            }
        }
        return names
    }
}

private extension Array where Element == UInt8 {
    func uint16(at index: Int) -> UInt16 {
        UInt16(self[index]) | UInt16(self[index + 1]) << 8
    }

    func uint32(at index: Int) -> UInt32 {
        UInt32(uint16(at: index)) | UInt32(uint16(at: index + 2)) << 16
    }

    func uint64(at index: Int) -> UInt64 {
        UInt64(uint32(at: index)) | UInt64(uint32(at: index + 4)) << 32
    }
}
